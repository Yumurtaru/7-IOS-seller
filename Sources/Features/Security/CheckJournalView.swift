import SwiftUI

// ============================================================================
//  Круг В (п. 11): «Журнал чеков» и «Удалённые из чеков» — только чтение
//  (routes/seller_check_journal.php, право «Безопасность»). Как в кабинете
//  (seller-check-journal.js): период, фильтры (касса, кассир, статус / причина,
//  подозрительные, с удалениями, товар, от суммы), сводка, кассиры, чеки с
//  парой «Было / Стало». Карточка чека — CheckJournalCardView.
// ============================================================================

enum CJMode { case journal, voids }

/// Фильтры отбора: правятся в окне черновиком и применяются одной кнопкой «Показать».
struct CJFilters: Equatable {
    var status = ""
    var reason = ""
    var cashier = ""
    var register = ""
    var riskOnly = false
    var cutsOnly = false
    var product = ""
    var minSum = ""

    /// Сколько фильтров включено (для подписи кнопки «Фильтры»).
    var count: Int {
        var n = 0
        for s in [status, reason, cashier, register, product.trimmingCharacters(in: .whitespaces), minSum.trimmingCharacters(in: .whitespaces)] where !s.isEmpty { n += 1 }
        if riskOnly { n += 1 }
        if cutsOnly { n += 1 }
        return n
    }
}

@MainActor
final class CheckJournalModel: ObservableObject {
    let mode: CJMode
    init(mode: CJMode) { self.mode = mode }

    /// По умолчанию 7 дней — как кабинет.
    @Published var sel = SRPeriodSel(code: "7days") {
        didSet {
            guard sel != oldValue else { return }
            if let f = sel.from, let t = sel.to, t < f { sel.to = f }
            reload()
        }
    }
    @Published private(set) var filters = CJFilters()
    @Published private(set) var data: CJListResponse?
    @Published private(set) var checks: [CJCheck] = []
    @Published private(set) var hasMore = false
    @Published private(set) var loading = false
    @Published private(set) var loadingMore = false
    @Published var state: LoadState = .idle
    /// Ошибка «Показать ещё» — alert; список остаётся.
    @Published var notice: String?
    /// Кассы и кассиры для выбора в фильтре: копятся с ответов (фильтр по кассиру сужает таблицу кассиров).
    @Published private(set) var registers: [CJRegister] = []
    @Published private(set) var knownCashiers: [String] = []

    private var page = 1
    private var gen = 0
    private var shownQuery: [String: String]?
    private var task: Task<Void, Never>?

    var suspicious: Int { data?.suspiciousFrom ?? 30 }

    func apply(_ f: CJFilters) {
        guard f != filters else { return }
        filters = f
        reload()
    }

    func filterCashier(_ name: String) {
        var f = filters
        f.cashier = name
        apply(f)
    }

    func toggleReason(_ r: String) {
        var f = filters
        f.reason = f.reason == r ? "" : r
        apply(f)
    }

    func reload() {
        task?.cancel()
        task = Task { await self.load() }
    }

    private func query(page: Int) -> [String: String]? {
        guard let r = CJLogic.range(code: sel.code, from: sel.from, to: sel.to) else { return nil }
        var q: [String: String] = ["from": r.from, "to": r.to, "limit": "30"]
        if page > 1 { q["page"] = String(page) }
        let f = filters
        if !f.cashier.isEmpty { q["cashier"] = f.cashier }
        if !f.register.isEmpty { q["register"] = f.register }
        if f.riskOnly { q["risk"] = "1" }
        let prod = f.product.trimmingCharacters(in: .whitespacesAndNewlines)
        if !prod.isEmpty { q["product"] = String(prod.prefix(80)) }
        if let m = Money.strict(f.minSum), m > 0 { q["min_sum"] = CJLogic.plain(m) }
        switch mode {
        case .journal:
            if !f.status.isEmpty { q["status"] = f.status }
            if f.cutsOnly { q["only_cuts"] = "1" }
        case .voids:
            if !f.reason.isEmpty { q["reason"] = f.reason }
        }
        return q
    }

    private func fetch(_ q: [String: String]) async throws -> CJListResponse {
        switch mode {
        case .journal: return try await API.shared.checkJournal(q)
        case .voids: return try await API.shared.checkVoids(q)
        }
    }

    func load() async {
        gen += 1
        let my = gen
        guard let q = query(page: 1) else {
            // «Период…» без обеих дат: ждём выбора, запрос не шлём.
            loading = false
            if data == nil { state = .idle }
            return
        }
        if data == nil { state = .loading }
        loading = true
        let r = await CJFetch.run(permission: "Безопасность и журнал") { try await self.fetch(q) }
        guard my == gen else { return }
        loading = false
        switch r {
        case .ok(let d):
            data = d
            checks = d.checks
            hasMore = d.hasMore ?? false
            page = 1
            shownQuery = q
            if !d.registers.isEmpty { registers = d.registers }
            for c in d.cashiers {
                if let n = c.cashier, !n.isEmpty, n != "—", !knownCashiers.contains(n) { knownCashiers.append(n) }
            }
            state = .loaded
        case .failed(let text):
            // Прежние чеки другого периода/фильтра под новым отбором не оставляем.
            if q != shownQuery { data = nil; checks = []; hasMore = false; shownQuery = nil }
            state = .failed(text)
        case .cancelled:
            if state == .loading { state = .idle }
        }
    }

    func loadMore() async {
        guard hasMore, !loadingMore, let q = query(page: page + 1) else { return }
        let my = gen
        loadingMore = true
        defer { loadingMore = false }
        do {
            let d = try await fetch(q)
            guard my == gen else { return }
            checks.append(contentsOf: d.checks)
            page += 1
            hasMore = d.hasMore ?? false
        } catch is CancellationError {
            // ушли с экрана — ничего
        } catch let e as APIDetailedError {
            if my == gen { notice = CJFetch.text(e, permission: "Безопасность и журнал") }
        } catch {
            if my == gen { notice = API.userText(error) }
        }
    }
}

struct CheckJournalView: View {
    let mode: CJMode
    @StateObject private var vm: CheckJournalModel
    @State private var showFilters = false
    @State private var allCashiers = false

    init(mode: CJMode) {
        self.mode = mode
        _vm = StateObject(wrappedValue: CheckJournalModel(mode: mode))
    }

    private var title: String { mode == .journal ? "Журнал чеков" : "Удалённые из чеков" }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                Text(mode == .journal
                     ? "Каждый чек кассы от первой позиции до оплаты или очистки: что добавили, что убрали, кто и почему. Чеки кассы версии 1.77.0 и новее."
                     : "Удалённые позиции, уменьшенное количество, очищенные чеки и отменённые оплаты: кто, когда, на какую сумму и чем закончился чек.")
                    .font(.footnote)
                    .foregroundColor(Brand.muted)
                    .fixedSize(horizontal: false, vertical: true)
                SRPeriodBar(sel: $vm.sel)
                filterRow
                if let d = vm.data {
                    summaryGrid(d)
                    notes(d)
                    if mode == .voids && !d.reasons.isEmpty { reasonsCard(d) }
                    if !d.cashiers.isEmpty { cashiersCard(d) }
                    if vm.checks.isEmpty {
                        Text(mode == .journal
                             ? "За период чеков не найдено."
                             : "За период никто ничего не удалял — или касса ещё не обновлена до версии 1.77.0.")
                            .font(.subheadline)
                            .foregroundColor(Brand.muted)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .multilineTextAlignment(.center)
                            .padding(.vertical, 24)
                    }
                }
                ForEach(Array(vm.checks.enumerated()), id: \.offset) { pair in
                    NavigationLink {
                        CheckJournalCardView(check: pair.element, suspicious: vm.suspicious)
                    } label: {
                        CJCheckRow(check: pair.element, suspicious: vm.suspicious)
                    }
                    .buttonStyle(.plain)
                }
                if vm.hasMore { moreButton }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .background(Brand.bg.ignoresSafeArea())
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                if vm.loading && vm.data != nil { ProgressView() }
            }
        }
        .refreshable { await vm.load() }
        .listState(vm.state, isEmpty: vm.data == nil,
                   emptyIcon: "calendar", emptyTitle: "Выберите даты периода",
                   retry: { vm.reload() })
        .task { if vm.state != .loaded { await vm.load() } }
        .errorAlert($vm.notice)
        .sheet(isPresented: $showFilters) {
            CJFiltersSheet(mode: mode, initial: vm.filters, registers: vm.registers,
                           cashiers: vm.knownCashiers, reasons: vm.data?.reasons ?? []) { f in
                vm.apply(f)
            }
        }
    }

    // ── Фильтры ─────────────────────────────────────────────────────────────
    private var filtersLabel: String {
        vm.filters.count > 0 ? "Фильтры, включено \(vm.filters.count)" : "Фильтры"
    }

    private var filterRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                FilterChip(title: "Фильтры", selected: vm.filters.count > 0, badge: vm.filters.count) {
                    showFilters = true
                }
                .accessibilityLabel(filtersLabel)
                FilterChip(title: "Только подозрительные", selected: vm.filters.riskOnly) {
                    var f = vm.filters
                    f.riskOnly.toggle()
                    vm.apply(f)
                }
                if !vm.filters.cashier.isEmpty {
                    FilterChip(title: "Кассир: \(vm.filters.cashier) ✕", selected: true) { vm.filterCashier("") }
                        .accessibilityLabel("Снять фильтр по кассиру \(vm.filters.cashier)")
                }
                if vm.filters.count > 0 {
                    FilterChip(title: "Сбросить", selected: false) { vm.apply(CJFilters()) }
                        .accessibilityLabel("Сбросить фильтры")
                }
            }
        }
    }

    // ── Сводка ──────────────────────────────────────────────────────────────
    private func summaryGrid(_ d: CJListResponse) -> some View {
        let s = d.summary
        let shareBase = mode == .journal ? "от оплаченных чеков" : "от выручки кассы"
        let share: Text? = (s?.sharePct).map { Text(verbatim: "\(CJLogic.num($0)) % \(shareBase)") }
        let risky = s?.riskyChecks ?? 0
        return LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
            SRMetricTile(label: "Чеков в отборе", value: "\(s?.checks ?? 0)")
            SRMetricTile(label: "Удалено позиций", value: "\(s?.removedPositions ?? 0)", sub: Text("удаления и уменьшения"))
            SRMetricTile(label: "На сумму", value: Money.rub(s?.removedSum ?? 0), sub: share)
            SRMetricTile(label: "Очищено / отменено", value: "\(s?.clearedChecks ?? 0)", sub: Text("чеков"))
            SRMetricTile(label: "Подозрительных", value: "\(risky)", sub: Text("риск от \(vm.suspicious)"))
        }
    }

    @ViewBuilder
    private func notes(_ d: CJListResponse) -> some View {
        if mode == .voids, let s = d.summary, (s.legacyChecks ?? 0) > 0 || s.legacyTruncated == true {
            VStack(alignment: .leading, spacing: 4) {
                if let n = s.legacyChecks, n > 0 {
                    Text("Чеков со старых касс (до 1.77.0, по журналу безопасности): \(n).")
                }
                if s.legacyTruncated == true {
                    Text("Старые кассы: показаны последние 5000 записей журнала безопасности — сузьте период.")
                }
            }
            .font(.footnote)
            .foregroundColor(Brand.muted)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func reasonsCard(_ d: CJListResponse) -> some View {
        SectionCard(title: "Причины") {
            WrapHStack(spacing: 8) {
                ForEach(Array(d.reasons.enumerated()), id: \.offset) { pair in
                    let r = pair.element
                    let name = r.reason ?? ""
                    FilterChip(title: "\(name) · \(r.count ?? 0) · \(Money.rub(r.sum ?? 0))",
                               selected: !name.isEmpty && vm.filters.reason == name) {
                        if !name.isEmpty { vm.toggleReason(name) }
                    }
                }
            }
        }
    }

    // ── Кассиры ─────────────────────────────────────────────────────────────
    private func cashiersCard(_ d: CJListResponse) -> some View {
        let list = allCashiers ? d.cashiers : Array(d.cashiers.prefix(5))
        return SectionCard(title: "Кассиры") {
            ForEach(Array(list.enumerated()), id: \.offset) { pair in
                cashierRow(pair.element)
                if pair.offset < list.count - 1 { Divider() }
            }
            if d.cashiers.count > 5 {
                let more: String = allCashiers ? "Свернуть" : "Показать всех (\(d.cashiers.count))"
                Button(more) { allCashiers.toggle() }
                    .font(.footnote.weight(.semibold))
                    .foregroundColor(Brand.accent)
            }
        }
    }

    private func cashierRow(_ c: CJCashier) -> some View {
        let name = c.cashier ?? "—"
        let hot = (c.timesAvg ?? 0) >= 2 || ((c.riskyChecks ?? 0) > 0 && (c.avgScore ?? 0) >= Double(vm.suspicious))
        var share = "Доля от продаж: " + (c.sharePct.map { "\(CJLogic.num($0)) %" } ?? "—")
        if let t = c.timesAvg { share += " (×\(CJLogic.num(t)) к среднему)" }
        let risk = "средний риск \(CJLogic.num(c.avgScore ?? 0)) · подозрительных: \(c.riskyChecks ?? 0)"
        return VStack(alignment: .leading, spacing: 3) {
            Text(name)
                .font(.subheadline.weight(.semibold))
                .foregroundColor(hot ? Brand.red : Brand.text)
            Text("Удалений: \(c.removals ?? 0) на \(Money.rub(c.removedSum ?? 0)) · очисток: \(c.clears ?? 0)")
                .font(.caption).foregroundColor(Brand.text)
            Text("\(share) · \(risk)")
                .font(.caption).foregroundColor(Brand.muted)
                .fixedSize(horizontal: false, vertical: true)
            if name != "—" && vm.filters.cashier != name {
                Button("Показать чеки") { vm.filterCashier(name) }
                    .font(.caption.weight(.semibold))
                    .foregroundColor(Brand.accent)
                    .accessibilityLabel("Показать чеки кассира \(name)")
            }
        }
    }

    private var moreButton: some View {
        Button {
            Task { await vm.loadMore() }
        } label: {
            HStack {
                Spacer()
                if vm.loadingMore { ProgressView() } else { Text("Показать ещё").font(.subheadline.weight(.semibold)) }
                Spacer()
            }
            .padding(.vertical, 12)
            .background(Brand.card)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .foregroundColor(Brand.accent)
        .disabled(vm.loadingMore)
    }
}

// ── Строка чека в списке ────────────────────────────────────────────────────
struct CJCheckRow: View {
    let check: CJCheck
    var suspicious = 30

    var body: some View {
        let c = check
        let level = CJLogic.riskLevel(c.risk?.score, suspicious: suspicious)
        let out = CJLogic.outcome(c.outcome, status: c.status)
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(CJView.period(c))
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(Brand.text)
                Spacer()
                CJView.riskBadge(c.risk?.score, level: level)
            }
            Text(CJView.whereLine(c))
                .font(.caption)
                .foregroundColor(Brand.muted)
            HStack(spacing: 6) {
                StatusBadge(text: c.statusLabel ?? (c.status ?? ""), color: CJView.statusColor(c.status))
                if let n = c.mergedFragments, n > 0 {
                    StatusBadge(text: "удалений до оплаты склеено: \(n)", color: Brand.muted)
                }
            }
            CJView.flags(c)
            CJView.deltaLine(c)
            let line = CJLogic.summaryLine(c)
            if !line.isEmpty {
                Text(line).font(.caption).foregroundColor(Brand.text)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(out.text)
                .font(.caption.weight(out.bad ? .semibold : .regular))
                .foregroundColor(out.bad ? Brand.red : Brand.muted)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Brand.card)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(level >= 1 ? Brand.red.opacity(0.6) : Color.clear, lineWidth: 1)
        )
        .accessibilityElement(children: .combine)
        .accessibilityHint("Открыть чек")
    }
}

// ── Общие куски строки и карточки ──────────────────────────────────────────
enum CJView {
    /// «30.11.2026 14:05:09 – 14:07:12».
    static func period(_ c: CJCheck) -> String {
        var s = CJLogic.dateTime(c.openedAt)
        if let last = c.lastAt, !last.isEmpty, last != c.openedAt { s += " – " + CJLogic.hm(last) }
        return s
    }

    /// «Чек № 12 · Касса 1 · Анна».
    static func whereLine(_ c: CJCheck) -> String {
        var parts: [String] = []
        if let n = CJLogic.receiptNumber(c) { parts.append("Чек № \(n)") }
        parts.append(c.register ?? "Касса")
        parts.append((c.cashier ?? "").isEmpty ? "—" : (c.cashier ?? ""))
        return parts.joined(separator: " · ")
    }

    static func statusColor(_ s: String?) -> Color {
        switch s {
        case "paid": return Brand.green
        case "cleared", "voided", "emptied": return Brand.red
        case "open", "parked": return SR.hex(0x2563EB)
        default: return Brand.muted
        }
    }

    static func riskBadge(_ score: Int?, level: Int) -> some View {
        let color: Color = level == 2 ? Brand.red : (level == 1 ? SR.warningBadge : Brand.muted)
        return StatusBadge(text: "риск \(score ?? 0)", color: color)
            .accessibilityLabel("Оценка риска \(score ?? 0) из 100")
    }

    @ViewBuilder
    static func flags(_ c: CJCheck) -> some View {
        let fl = c.risk?.flags ?? []
        if !fl.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(fl.enumerated()), id: \.offset) { pair in
                    Label(pair.element.label ?? (pair.element.code ?? ""), systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundColor(SR.warningBadge)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    /// «Было 1 200 ₽ → стало 900 ₽ (−300 ₽)» или «Изменений в чеке не было».
    @ViewBuilder
    static func deltaLine(_ c: CJCheck) -> some View {
        if CJLogic.hasChanges(c), let cmp = c.compare {
            let d = cmp.delta ?? 0
            let sign = d < 0 ? "\u{2212}" : "+"
            let mag = d < 0 ? -d : d
            Text("Было \(CJLogic.money(cmp.beforeTotal)) → стало \(CJLogic.money(cmp.afterTotal)) (\(sign)\(Money.rub(mag)))")
                .font(.caption.weight(.semibold))
                .foregroundColor(d < 0 ? Brand.red : Brand.text)
                .fixedSize(horizontal: false, vertical: true)
        } else if c.compare != nil {
            Text("Изменений в чеке не было").font(.caption).foregroundColor(Brand.muted)
        } else if let rs = c.removedSum, rs > 0 {
            Text("Удалено на \(Money.rub(rs))").font(.caption.weight(.semibold)).foregroundColor(Brand.red)
        }
    }
}

// ── Окно фильтров ───────────────────────────────────────────────────────────
struct CJFiltersSheet: View {
    let mode: CJMode
    let registers: [CJRegister]
    let cashiers: [String]
    let reasons: [CJReason]
    let onApply: (CJFilters) -> Void
    @State private var f: CJFilters
    @Environment(\.dismiss) private var dismiss

    init(mode: CJMode, initial: CJFilters, registers: [CJRegister], cashiers: [String], reasons: [CJReason],
         onApply: @escaping (CJFilters) -> Void) {
        self.mode = mode
        self.registers = registers
        self.cashiers = cashiers
        self.reasons = reasons
        self.onApply = onApply
        _f = State(initialValue: initial)
    }

    private static let statuses: [(String, String)] = [
        ("", "Любой статус"), ("paid", "Оплачен"), ("cleared", "Очищен"), ("voided", "Оплата отменена"),
        ("emptied", "Все позиции удалены"), ("parked", "Отложен"), ("open", "Открыт"), ("abandoned", "Брошен"),
    ]

    private var minSumBad: Bool {
        let t = f.minSum.trimmingCharacters(in: .whitespaces)
        return !t.isEmpty && Money.strict(t) == nil
    }

    var body: some View {
        NavigationView {
            Form {
                Section {
                    Picker("Касса", selection: $f.register) {
                        Text("Все кассы").tag("")
                        ForEach(Array(registers.enumerated()), id: \.offset) { pair in
                            Text(pair.element.name ?? (pair.element.key ?? "")).tag(pair.element.key ?? "")
                        }
                    }
                    Picker("Кассир", selection: $f.cashier) {
                        Text("Все кассиры").tag("")
                        ForEach(cashierOptions, id: \.self) { name in
                            Text(name).tag(name)
                        }
                    }
                    if mode == .journal {
                        Picker("Статус", selection: $f.status) {
                            ForEach(Self.statuses, id: \.0) { code, title in
                                Text(title).tag(code)
                            }
                        }
                    } else {
                        Picker("Причина", selection: $f.reason) {
                            Text("Любая причина").tag("")
                            ForEach(reasonOptions, id: \.self) { r in
                                Text(r).tag(r)
                            }
                        }
                    }
                }
                Section {
                    Toggle("Только подозрительные", isOn: $f.riskOnly)
                    if mode == .journal {
                        Toggle("Только с удалениями", isOn: $f.cutsOnly)
                    }
                }
                Section {
                    TextField("Товар (часть названия)", text: $f.product)
                        .textInputAutocapitalization(.never)
                    TextField("От суммы, ₽", text: $f.minSum)
                        .keyboardType(.decimalPad)
                } footer: {
                    if minSumBad {
                        Text("Сумма — число, например 500 или 1250,50").foregroundColor(Brand.red)
                    }
                }
                Section {
                    Button("Сбросить фильтры") { f = CJFilters() }
                        .foregroundColor(Brand.red)
                }
            }
            .navigationTitle("Фильтры")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Показать") {
                        onApply(f)
                        dismiss()
                    }
                    .disabled(minSumBad)
                }
            }
        }
    }

    /// Выбранный кассир остаётся в списке, даже если в новом ответе его нет.
    private var cashierOptions: [String] {
        var out = cashiers
        if !f.cashier.isEmpty && !out.contains(f.cashier) { out.insert(f.cashier, at: 0) }
        return out
    }

    private var reasonOptions: [String] {
        var out: [String] = []
        for r in reasons { if let s = r.reason, !s.isEmpty, !out.contains(s) { out.append(s) } }
        if !f.reason.isEmpty && !out.contains(f.reason) { out.insert(f.reason, at: 0) }
        return out
    }
}
