import SwiftUI

// ============================================================================
//  Круг В (п. 11): «Разборы отклонений» — очередь разборов «Аналитики краж»
//  (GET /api/seller/theft-analytics/cases, право «Безопасность») и окно
//  «Разбор операции» (GET|PUT …/cases/{key}): статус по допустимым переходам
//  сервера, ответственный, ущерб, заметка, история. Как вкладка «Разборы»
//  кабинета (theft-analytics.js). Вердикт «норма»/«нарушение» сервер сам
//  отмечает и в «Контроле потерь».
// ============================================================================

@MainActor
final class TheftCasesModel: ObservableObject {
    @Published var sel = SRPeriodSel(code: "30days") {
        didSet {
            guard sel != oldValue else { return }
            if let f = sel.from, let t = sel.to, t < f { sel.to = f }
            savedNotice = nil
            reload()
        }
    }
    /// "" — все; open — открытые (по умолчанию, как кабинет); иначе код статуса.
    @Published private(set) var filter = "open"
    @Published private(set) var data: TheftCasesList?
    @Published private(set) var loading = false
    @Published var state: LoadState = .idle
    /// «Разбор сохранён» — под периодом, до следующей загрузки.
    @Published var savedNotice: String?

    private var gen = 0
    private var shownQuery: [String: String]?
    private var task: Task<Void, Never>?

    func setFilter(_ f: String) {
        guard f != filter else { return }
        filter = f
        savedNotice = nil
        reload()
    }

    func reload() {
        task?.cancel()
        task = Task { await self.load() }
    }

    func afterSave(_ text: String) {
        reload()
        savedNotice = text
    }

    func load() async {
        gen += 1
        let my = gen
        guard var q = sel.query else {
            loading = false
            if data == nil { state = .idle }
            return
        }
        if !filter.isEmpty { q["status"] = filter }
        if data == nil { state = .loading }
        loading = true
        let r = await CJFetch.run(permission: "Безопасность и журнал") { try await API.shared.theftCases(q) }
        guard my == gen else { return }
        loading = false
        switch r {
        case .ok(let d):
            data = d
            shownQuery = q
            state = .loaded
        case .failed(let text):
            if q != shownQuery { data = nil; shownQuery = nil; savedNotice = nil }
            state = .failed(text)
        case .cancelled:
            if state == .loading { state = .idle }
        }
    }
}

/// Цель окна разбора (.sheet(item:)).
struct TheftCaseTarget: Identifiable {
    let id: String
    let item: TheftCaseItem
}

struct TheftCasesView: View {
    @StateObject private var vm = TheftCasesModel()
    @State private var target: TheftCaseTarget?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                SRPeriodBar(sel: $vm.sel)
                chips
                if let n = vm.savedNotice {
                    Label(n, systemImage: "checkmark.circle.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(Brand.green)
                }
                if let d = vm.data {
                    if d.enabled == false {
                        Text("Разборы недоступны: базе не хватает прав на создание таблицы. Отклонения видны, но сохранить вердикт нельзя.")
                            .font(.footnote)
                            .foregroundColor(Brand.text)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(SR.warning.opacity(0.18))
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    if d.items.isEmpty {
                        Text(vm.filter == "open" ? "Открытых разборов нет — всё разобрано." : "В этом статусе ничего нет.")
                            .font(.subheadline)
                            .foregroundColor(Brand.muted)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 24)
                    }
                    ForEach(Array(d.items.enumerated()), id: \.offset) { pair in
                        Button {
                            openCase(pair.element)
                        } label: {
                            TheftCaseRow(item: pair.element)
                        }
                        .buttonStyle(.plain)
                    }
                    if let total = d.total, total > d.items.count {
                        Text("Показаны \(d.items.count) из \(total).")
                            .font(.caption).foregroundColor(Brand.muted)
                    }
                    Text("Разбор — что вы выяснили по операции. «Проверено — норма» убирает её из индекса риска, «Нарушение» требует описания. Отметка видна и в «Контроле потерь».")
                        .font(.caption)
                        .foregroundColor(Brand.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .background(Brand.bg.ignoresSafeArea())
        .navigationTitle("Разборы отклонений")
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
        .sheet(item: $target) { t in
            TheftCaseSheet(item: t.item,
                           assignees: vm.data?.assignees ?? [],
                           enabled: vm.data?.enabled != false) { text in
                vm.afterSave(text)
            }
        }
    }

    private func openCase(_ item: TheftCaseItem) {
        guard let key = item.key, !key.isEmpty else { return }
        target = TheftCaseTarget(id: key, item: item)
    }

    private var chips: some View {
        let counts = vm.data?.counts ?? [:]
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(CJLogic.caseChips, id: \.0) { chip in
                    let n = counts[chip.code.isEmpty ? "all" : chip.code] ?? 0
                    FilterChip(title: chip.title, selected: vm.filter == chip.code, badge: n) {
                        vm.setFilter(chip.code)
                    }
                    .accessibilityLabel("\(chip.title): \(n)")
                }
            }
        }
    }
}

// ── Строка разбора ──────────────────────────────────────────────────────────
struct TheftCaseRow: View {
    let item: TheftCaseItem

    var body: some View {
        let sev = SR.severity(item.severity)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                StatusBadge(text: sev.0, color: sev.1)
                Spacer()
                StatusBadge(text: item.statusLabel ?? (item.status ?? ""), color: TheftCaseRow.statusColor(item.status))
            }
            Text(item.title ?? "Операция")
                .font(.subheadline.weight(.semibold))
                .foregroundColor(Brand.text)
            Text(TheftCaseRow.metaLine(item))
                .font(.caption)
                .foregroundColor(Brand.muted)
            if let d = item.detail, !d.isEmpty {
                Text(d).font(.caption).foregroundColor(Brand.text)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let c = item.caseState {
                let extra = TheftCaseRow.caseLine(c)
                if !extra.isEmpty {
                    Text(extra).font(.caption).foregroundColor(Brand.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if item.outsidePeriod == true {
                Text("Операция из другого периода — разбор менялся в этом").font(.caption2).foregroundColor(Brand.muted)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Brand.card)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityHint("Открыть разбор")
    }

    static func statusColor(_ s: String?) -> Color {
        switch s {
        case "new": return SR.warningBadge
        case "in_work", "escalated": return SR.hex(0x2563EB)
        case "violation": return Brand.red
        case "normal", "training": return Brand.green
        default: return Brand.muted
        }
    }

    /// «Анна · 1 250 ₽ · 30.11.2026 14:05».
    static func metaLine(_ i: TheftCaseItem) -> String {
        var parts: [String] = []
        if let a = i.actor, !a.isEmpty { parts.append(a) }
        if let m = i.amount { parts.append(Money.rub(m)) }
        if let at = i.at, !at.isEmpty { parts.append(CJLogic.dateTime(at)) }
        return parts.joined(separator: " · ")
    }

    /// «Ответственный: … · ущерб … · заметка».
    static func caseLine(_ c: TheftCaseState) -> String {
        var parts: [String] = []
        if let a = c.assignee, !a.isEmpty { parts.append("Ответственный: " + a) }
        if let d = c.damage { parts.append("ущерб " + Money.rub(d)) }
        if let n = c.note, !n.isEmpty { parts.append(n) }
        return parts.joined(separator: " · ")
    }
}

// ── Окно «Разбор операции» ──────────────────────────────────────────────────
struct TheftCaseSheet: View {
    let item: TheftCaseItem
    let assignees: [TheftAssignee]
    let enabled: Bool
    let onSaved: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var detail: TheftCaseDetail?
    @State private var loadState: LoadState = .idle
    @State private var status = "new"
    @State private var assignee = 0
    @State private var damage = ""
    @State private var note = ""
    @State private var busy = false
    @State private var error: String?
    @State private var askViolation = false

    private var key: String { item.key ?? "" }
    private var current: String { detail?.status ?? item.status ?? "new" }
    private var allowed: [String] {
        CJLogic.allowedStatuses(current: current, transitions: detail?.transitions?.map ?? [:])
    }
    private var canSave: Bool { enabled && detail != nil && !busy }

    var body: some View {
        NavigationView {
            Form {
                Section { operationInfo }
                if loadState == .loading && detail == nil {
                    Section { HStack { Spacer(); ProgressView(); Spacer() } }
                }
                if case .failed(let text) = loadState, detail == nil {
                    Section {
                        Text(text).foregroundColor(Brand.red)
                        Button("Повторить") { Task { await load(fill: true) } }
                    }
                }
                if detail != nil { formSections }
                if let error {
                    Section {
                        Text(error)
                            .foregroundColor(Brand.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if let h = detail?.history, !h.isEmpty { historySection(h) }
            }
            .navigationTitle("Разбор операции")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { dismiss() }.disabled(busy)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if busy {
                        ProgressView()
                    } else {
                        Button("Сохранить") { trySave() }
                            .disabled(!canSave)
                    }
                }
            }
            .task { if detail == nil { await load(fill: true) } }
            .alert("Отметить нарушение?", isPresented: $askViolation) {
                Button("Отметить") { startSave() }
                Button("Отмена", role: .cancel) {}
            } message: {
                Text("Вердикт попадёт в «Контроль потерь» и в индекс риска сотрудника.")
            }
        }
        .interactiveDismissDisabled(busy)
    }

    // ── Операция ────────────────────────────────────────────────────────────
    private var operationInfo: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(item.title ?? (detail?.snapshot?.title ?? "Операция"))
                .font(.headline)
                .foregroundColor(Brand.text)
            let meta = TheftCaseRow.metaLine(item)
            if !meta.isEmpty {
                Text(meta).font(.subheadline).foregroundColor(Brand.muted)
            }
            if let d = item.detail, !d.isEmpty {
                Text(d).font(.subheadline).foregroundColor(Brand.text)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let a = item.advice, !a.isEmpty {
                Text(a).font(.caption).foregroundColor(Brand.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 2)
    }

    // ── Поля ────────────────────────────────────────────────────────────────
    @ViewBuilder
    private var formSections: some View {
        Section {
            Picker("Статус", selection: $status) {
                ForEach(allowed, id: \.self) { s in
                    Text(CJLogic.caseStatusLabels[s] ?? s).tag(s)
                }
            }
        } footer: {
            if CJLogic.finalStatuses.contains(current) {
                Text("Чтобы поменять вердикт, сначала верните разбор «В работу».")
            }
        }
        Section {
            Picker("Ответственный", selection: $assignee) {
                Text("Не назначен").tag(0)
                ForEach(assigneeOptions, id: \.0) { a in
                    Text(a.name).tag(a.id)
                }
            }
        }
        Section {
            TextField("Ущерб, ₽", text: $damage)
                .keyboardType(.decimalPad)
        } footer: {
            Text("Сумма, которую заведение потеряло по итогам проверки (необязательно).")
        }
        Section {
            TextField("Что проверили (чек, видео, смена) и что решили", text: $note, axis: .vertical)
                .lineLimit(3...8)
        } header: {
            Text("Заметка")
        } footer: {
            if status == "violation" {
                Text("Для нарушения заметка обязательна.")
            }
        }
    }

    /// Список ответственных; назначенный, которого нет в списке (уволен), — тоже виден.
    private var assigneeOptions: [(id: Int, name: String)] {
        var out: [(id: Int, name: String)] = []
        for a in assignees {
            if let id = a.userId, id > 0 { out.append((id, a.name ?? "Сотрудник")) }
        }
        if assignee > 0 && !out.contains(where: { $0.id == assignee }) {
            out.insert((assignee, detail?.caseState?.assignee ?? "Сотрудник"), at: 0)
        }
        return out
    }

    private func historySection(_ h: [TheftHistoryEntry]) -> some View {
        Section {
            ForEach(Array(h.enumerated()), id: \.offset) { pair in
                historyRow(pair.element)
            }
        } header: {
            Text("История (\(h.count))")
        }
    }

    private func historyRow(_ e: TheftHistoryEntry) -> some View {
        var line = "\(e.by ?? "Кто-то") · \(CJLogic.dateTime(e.at))"
        if (e.fromStatus ?? "") != (e.toStatus ?? "") {
            line += " — \(e.fromLabel ?? "") → \(e.toLabel ?? "")"
        } else {
            line += " — изменения"
        }
        if let d = e.damageTo { line += " · ущерб: \(Money.rub(d))" }
        if e.assigneeChanged { line += " · ответственный изменён" }
        return VStack(alignment: .leading, spacing: 2) {
            Text(line).font(.caption).foregroundColor(Brand.text)
                .fixedSize(horizontal: false, vertical: true)
            if let n = e.note, !n.isEmpty {
                Text(n).font(.caption).foregroundColor(Brand.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    // ── Загрузка и сохранение ───────────────────────────────────────────────
    private func load(fill: Bool) async {
        guard !key.isEmpty else { return }
        loadState = .loading
        let r = await CJFetch.run(permission: "Безопасность и журнал") { try await API.shared.theftCase(key: key) }
        switch r {
        case .ok(let d):
            detail = d
            loadState = .loaded
            if fill { fillForm(d) }
        case .failed(let text):
            loadState = .failed(text)
        case .cancelled:
            loadState = .idle
        }
    }

    private func fillForm(_ d: TheftCaseDetail) {
        status = d.status ?? item.status ?? "new"
        assignee = d.caseState?.assigneeUserId ?? 0
        if let dm = d.caseState?.damage {
            damage = CJLogic.plain(dm).replacingOccurrences(of: ".", with: ",")
        } else {
            damage = ""
        }
        note = d.caseState?.note ?? ""
    }

    private func trySave() {
        error = nil
        guard canSave else { return }
        if status == "violation" && note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            error = "Опишите нарушение — что случилось и что сделали"
            return
        }
        if case .failure = CJLogic.damage(damage) {
            error = "Ущерб — число рублей, например 1250,50"
            return
        }
        if status == "violation" && current != "violation" {
            askViolation = true
            return
        }
        startSave()
    }

    private func startSave() {
        Task { @MainActor in await save() }
    }

    private func save() async {
        guard !busy, case .success(let dmg) = CJLogic.damage(damage) else { return }
        busy = true
        defer { busy = false }
        self.error = nil
        let assigneeValue: Any = assignee > 0 ? (assignee as Any) : (NSNull() as Any)
        let damageValue: Any = dmg.map { CJLogic.plain($0) as Any } ?? (NSNull() as Any)
        // PUT частичный: поле, которого нет в теле, сервер не трогает. Шлём только изменённое —
        // иначе уволенный ответственный даёт 422 и вердикт не сохранить.
        let loaded = detail?.caseState
        let sentStatus = status
        var payload: [String: Any?] = ["status": status]
        if assignee != (loaded?.assigneeUserId ?? 0) { payload["assignee_user_id"] = assigneeValue }
        if dmg != loaded?.damage { payload["damage"] = damageValue }
        let sentNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        let loadedNote = (loaded?.note ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if sentNote != loadedNote { payload["note"] = note }
        payload["snapshot"] = snapshot()
        do {
            let d = try await API.shared.saveTheftCase(key: key, body: payload)
            detail = d
            fillForm(d)
            onSaved("Разбор сохранён")
            dismiss()
        } catch let e as APIDetailedError {
            self.error = CJFetch.text(e, permission: "Безопасность и журнал")
        } catch is CancellationError {
            self.error = "Связь прервалась — разбор мог сохраниться. Проверьте статус после обновления."
        } catch let e as APIError {
            switch e {
            case .network, .timeout, .http, .decoding:
                // Ответ не дошёл: запрос мог выполниться. Перечитываем разбор и показываем, что сохранено.
                await load(fill: false)
                if let d = detail, d.status == sentStatus,
                   (d.caseState?.note ?? "").trimmingCharacters(in: .whitespacesAndNewlines) == sentNote {
                    fillForm(d)
                }
                self.error = "Разбор мог сохраниться — проверьте и нажмите «Сохранить» ещё раз"
            default:
                self.error = e.localizedDescription
            }
        } catch {
            self.error = API.userText(error)
        }
    }

    /// Снимок операции — как кабинет: сервер дополнит им разбор, если день уже пересчитан.
    private func snapshot() -> [String: Any] {
        var s: [String: Any] = [:]
        if let v = item.title { s["title"] = v }
        if let v = item.detail { s["detail"] = v }
        if let v = item.actor { s["actor"] = v }
        if let v = item.actorKey { s["actor_key"] = v }
        if let v = item.amount { s["amount"] = CJLogic.plain(v) }
        if let v = item.at { s["at"] = v }
        if let v = item.severity { s["severity"] = v }
        return s
    }
}
