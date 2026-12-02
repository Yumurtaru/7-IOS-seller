import SwiftUI

// ============================================================================
//  «Подари кофе» и «Подвешенный хлеб» — экран продавца (паритет с веб-кабинетом:
//  Настройки → «Подарки»). Гость покупает на кассе товар в подарок другу (по номеру
//  телефона) или «подвешивает» его для любого, кто попросит; здесь владелец включает
//  приём, задаёт сроки, выбирает товары «Подвесить» и смотрит отчёт.
//  Сервер: /api/seller/gifts/settings | products | report (routes/gifts.php).
// ============================================================================

@MainActor
final class TreatGiftsViewModel: ObservableObject {
    // ── Настройки ──
    @Published var settingsState: LoadState = .idle
    @Published var accept = true
    @Published var giftDays = 30
    @Published var hangDays = 90
    @Published var hang: [TreatGiftProduct] = []
    @Published var featureEnabled = true
    @Published var dirty = false
    @Published var saving = false
    @Published var saveError: String?
    @Published var savedNote: String?

    // ── Поиск товара для «Подвесить» ──
    @Published var query = ""
    @Published var found: [TreatGiftProduct] = []
    @Published var searching = false

    // ── Отчёт ──
    @Published var reportState: LoadState = .idle
    @Published var summary: TreatGiftSummary?
    @Published var items: [TreatGiftItem] = []
    @Published var kind: String? { didSet { if kind != oldValue { reloadReport() } } }
    @Published var status: String? { didSet { if status != oldValue { reloadReport() } } }
    @Published var period: Period = .all { didSet { if period != oldValue { reloadReport() } } }
    @Published var loadingMore = false
    private var page = 1
    private var pages = 1
    private var reportGen = 0

    enum Period: String, CaseIterable {
        case all, days7, days30, month
        var title: String {
            switch self {
            case .all: return "Всё время"
            case .days7: return "7 дней"
            case .days30: return "30 дней"
            case .month: return "Этот месяц"
            }
        }
    }

    static let kinds: [(String?, String)] = [(nil, "Все"), ("gift", "Подарки"), ("hang", "Подвешено")]
    static let statuses: [(String?, String)] = [
        (nil, "Любой статус"), ("active", "Не выдан"), ("used", "Выдан"),
        ("expired", "Истёк"), ("refunded", "Возвращён"),
    ]

    var hasMore: Bool { page < pages }

    // ── Настройки ──────────────────────────────────────────────────────────

    func loadSettings() async {
        if settingsState != .loaded { settingsState = .loading }
        do {
            apply(try await API.shared.treatGiftSettings())
            settingsState = .loaded
        } catch is CancellationError {
            if settingsState == .loading { settingsState = .idle }
        } catch {
            settingsState = .failed(error.localizedDescription)
        }
    }

    private func apply(_ s: TreatGiftSettings) {
        accept = s.accept ?? true
        giftDays = min(max(s.giftDays ?? 30, 7), 90)
        hangDays = min(max(s.hangDays ?? 90, 30), 180)
        hang = (s.hangProducts ?? []).filter { $0.id > 0 }
        featureEnabled = s.featureEnabled ?? true
        dirty = false
    }

    func addHang(_ p: TreatGiftProduct) {
        guard p.id > 0, !hang.contains(where: { $0.id == p.id }) else { return }
        guard hang.count < 300 else {
            saveError = "Не больше 300 товаров"
            return
        }
        hang.append(p)
        found.removeAll { $0.id == p.id }
        dirty = true
        savedNote = nil
    }

    func removeHang(_ p: TreatGiftProduct) {
        hang.removeAll { $0.id == p.id }
        dirty = true
        savedNote = nil
    }

    func markDirty() {
        dirty = true
        savedNote = nil
    }

    func save() async {
        guard !saving else { return }
        saving = true
        defer { saving = false }
        saveError = nil
        do {
            let s = try await API.shared.saveTreatGiftSettings(
                accept: accept, giftDays: giftDays, hangDays: hangDays,
                hangProductIds: hang.map { $0.id })
            apply(s)
            savedNote = "Сохранено"
        } catch is CancellationError {
            return
        } catch {
            saveError = error.localizedDescription
        }
    }

    /// Поиск с паузой 0,25 с (как в кабинете); от 2 букв.
    func search() async {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard q.count >= 2 else {
            found = []
            searching = false
            return
        }
        try? await Task.sleep(nanoseconds: 250_000_000)
        guard !Task.isCancelled else { return }
        searching = true
        defer { searching = false }
        guard let list = try? await API.shared.treatGiftProducts(query: q), !Task.isCancelled else { return }
        let taken = Set(hang.map { $0.id })
        found = list.filter { $0.id > 0 && !taken.contains($0.id) }
    }

    // ── Отчёт ──────────────────────────────────────────────────────────────

    private var range: (String?, String?) {
        let now = Date()
        switch period {
        case .all: return (nil, nil)
        case .days7: return (DateFmt.ymdMoscow(now.addingTimeInterval(-6 * 86_400)), DateFmt.ymdMoscow(now))
        case .days30: return (DateFmt.ymdMoscow(now.addingTimeInterval(-29 * 86_400)), DateFmt.ymdMoscow(now))
        case .month:
            let today = DateFmt.ymdMoscow(now)
            return (String(today.prefix(8)) + "01", today)
        }
    }

    private func reloadReport() {
        items = []
        reportState = .loading
        Task { await loadReport(reset: true) }
    }

    func loadReport(reset: Bool) async {
        reportGen += 1
        let myGen = reportGen
        let nextPage = reset ? 1 : page + 1
        if reset && items.isEmpty { reportState = .loading }
        if !reset { loadingMore = true }
        defer { if myGen == reportGen { loadingMore = false } }
        let (from, to) = range
        do {
            let r = try await API.shared.treatGiftReport(kind: kind, status: status, from: from, to: to, page: nextPage)
            guard myGen == reportGen else { return }
            if reset {
                items = r.items ?? []
                summary = r.summary
            } else {
                let have = Set(items.map { $0.id })
                items += (r.items ?? []).filter { !have.contains($0.id) }
            }
            page = r.page ?? nextPage
            pages = max(r.pages ?? 1, 1)
            reportState = .loaded
        } catch is CancellationError {
            if myGen == reportGen && reportState == .loading { reportState = .idle }
        } catch {
            guard myGen == reportGen else { return }
            if reset { reportState = .failed(error.localizedDescription) }
        }
    }
}

struct TreatGiftsView: View {
    @StateObject private var vm = TreatGiftsViewModel()
    @State private var tab = 0
    /// Изменения сохраняет только право «Клиенты → бонусы» (customers.bonus), как на сервере.
    private var canEdit: Bool { Session.shared.can("customers.bonus") }

    var body: some View {
        VStack(spacing: 0) {
            Picker("Раздел", selection: $tab) {
                Text("Настройки").tag(0)
                Text("Отчёт").tag(1)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16).padding(.vertical, 10)
            if tab == 0 {
                settingsForm
            } else {
                reportList
            }
        }
        .background(Brand.bg.ignoresSafeArea())
        .navigationTitle("Подарки и подвешенное")
        .navigationBarTitleDisplayMode(.inline)
        // Якорь загрузки — на всём экране (не на пустой ветке), иначе .task не срабатывает.
        .task { if vm.settingsState != .loaded { await vm.loadSettings() } }
        .task { if vm.reportState != .loaded { await vm.loadReport(reset: true) } }
    }

    // ── Настройки ──────────────────────────────────────────────────────────

    private var settingsForm: some View {
        Form {
            Section {
                Text("Гость покупает на кассе товар в подарок другу (по номеру телефона) или «подвешивает» его для любого, кто попросит. Оплата — только на кассе, выдать подарок можно только у вас.")
                    .font(.footnote).foregroundColor(Brand.muted)
                    .fixedSize(horizontal: false, vertical: true)
                if !vm.featureEnabled {
                    Text("Раздел «Подарки» сейчас выключен администратором площадки — настройки сохранятся и заработают после включения.")
                        .font(.footnote).foregroundColor(Brand.amber)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .listRowBackground(Brand.card)
            switch vm.settingsState {
            case .loading, .idle:
                Section { HStack { Spacer(); ProgressView(); Spacer() } }
                    .listRowBackground(Brand.card)
            case .failed(let msg):
                Section {
                    Text(msg).font(.footnote).foregroundColor(Brand.red)
                    Button("Повторить") { Task { await vm.loadSettings() } }
                }
                .listRowBackground(Brand.card)
            case .loaded:
                mainSettings
                hangSection
                saveSection
            }
        }
        .scrollContentBackground(.hidden)
        .refreshable { await vm.loadSettings() }
        // Поиск товара «Подвесить» — на всей форме (модификатор на Section List
        // раздал бы его каждой строке).
        .task(id: vm.query) { await vm.search() }
    }

    @ViewBuilder
    private var mainSettings: some View {
        Section {
            Toggle(isOn: Binding(get: { vm.accept }, set: { vm.accept = $0; vm.markDirty() })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Принимать подарки на кассе").foregroundColor(Brand.text)
                    Text("Выключите — на кассе пропадут «Подарком…» и «Подвесить…».")
                        .font(.caption).foregroundColor(Brand.muted)
                }
            }
            .tint(Brand.green)
            Stepper(value: Binding(get: { vm.giftDays }, set: { vm.giftDays = $0; vm.markDirty() }), in: 7...90) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Срок подарка: \(vm.giftDays) дн.").foregroundColor(Brand.text)
                    Text("От 7 до 90. За 3 дня получатель получит напоминание.")
                        .font(.caption).foregroundColor(Brand.muted)
                }
            }
            Stepper(value: Binding(get: { vm.hangDays }, set: { vm.hangDays = $0; vm.markDirty() }), in: 30...180) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Срок подвешенного: \(vm.hangDays) дн.").foregroundColor(Brand.text)
                    Text("От 30 до 180.").font(.caption).foregroundColor(Brand.muted)
                }
            }
        }
        .disabled(!canEdit)
        .listRowBackground(Brand.card)
    }

    @ViewBuilder
    private var hangSection: some View {
        Section {
            if vm.hang.isEmpty {
                Text("Пока ничего не выбрано — «Подвесить» на кассе недоступно.")
                    .font(.footnote).foregroundColor(Brand.muted)
            }
            ForEach(vm.hang) { p in
                HStack {
                    Text(p.name ?? "—").foregroundColor(Brand.text)
                    Spacer()
                    if canEdit {
                        Button { vm.removeHang(p) } label: {
                            Image(systemName: "xmark.circle.fill").foregroundColor(Brand.muted)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Убрать \(p.name ?? "товар")")
                    }
                }
            }
            if canEdit {
                TextField("Найти товар, например «Хлеб»", text: $vm.query)
                    .autocorrectionDisabled()
                if vm.searching { ProgressView() }
                ForEach(vm.found) { p in
                    Button { vm.addHang(p) } label: {
                        HStack {
                            Image(systemName: "plus.circle").foregroundColor(Brand.accent)
                            Text(p.name ?? "—").foregroundColor(Brand.text)
                            Spacer()
                            Text(Money.rub(p.price)).font(.caption).foregroundColor(Brand.muted)
                        }
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Добавить \(p.name ?? "товар")")
                }
                if vm.query.trimmingCharacters(in: .whitespaces).count >= 2 && !vm.searching && vm.found.isEmpty {
                    Text("Ничего не найдено").font(.footnote).foregroundColor(Brand.muted)
                }
            }
        } header: {
            Text("Что можно «Подвесить»")
        }
        .listRowBackground(Brand.card)
    }

    @ViewBuilder
    private var saveSection: some View {
        Section {
            if let e = vm.saveError {
                Text(e).font(.footnote).foregroundColor(Brand.red)
            }
            if canEdit {
                Button {
                    Task { await vm.save() }
                } label: {
                    HStack {
                        Spacer()
                        if vm.saving { ProgressView() } else { Text(vm.savedNote ?? "Сохранить").bold() }
                        Spacer()
                    }
                }
                .disabled(vm.saving || !vm.dirty)
            } else {
                Text("Менять настройки может сотрудник с правом «Начислять и списывать бонусы».")
                    .font(.footnote).foregroundColor(Brand.muted)
            }
        }
        .listRowBackground(Brand.card)
    }

    // ── Отчёт ──────────────────────────────────────────────────────────────

    private var reportList: some View {
        List {
            Section {
                filters
            }
            .listRowBackground(Brand.card)
            if let s = vm.summary {
                Section("Итоги") {
                    summaryRow("Продано", s.soldQty, s.soldAmount)
                    summaryRow("Выдано", s.redeemedQty, s.redeemedAmount)
                    summaryRow("Не выдано (обязательства)", s.outstandingQty, s.outstandingAmount)
                    summaryRow("Истекло", s.expiredQty, s.expiredAmount)
                    summaryRow("Возвращено", s.refundedQty, s.refundedAmount)
                }
                .listRowBackground(Brand.card)
            }
            Section {
                switch vm.reportState {
                case .loading, .idle:
                    HStack { Spacer(); ProgressView(); Spacer() }
                case .failed(let msg):
                    Text(msg).font(.footnote).foregroundColor(Brand.red)
                    Button("Повторить") { Task { await vm.loadReport(reset: true) } }
                case .loaded:
                    if vm.items.isEmpty {
                        Text("Подарков пока нет").font(.footnote).foregroundColor(Brand.muted)
                    }
                    ForEach(vm.items) { g in
                        giftRow(g)
                    }
                    if vm.hasMore {
                        Button {
                            Task { await vm.loadReport(reset: false) }
                        } label: {
                            HStack {
                                Spacer()
                                if vm.loadingMore { ProgressView() } else { Text("Показать ещё") }
                                Spacer()
                            }
                        }
                        .disabled(vm.loadingMore)
                    }
                }
            }
            .listRowBackground(Brand.card)
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .refreshable { await vm.loadReport(reset: true) }
    }

    private var filters: some View {
        VStack(alignment: .leading, spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(TreatGiftsViewModel.kinds, id: \.1) { value, title in
                        FilterChip(title: title, selected: vm.kind == value) { vm.kind = value }
                    }
                }
            }
            HStack {
                Picker("Статус", selection: $vm.status) {
                    ForEach(TreatGiftsViewModel.statuses, id: \.1) { value, title in
                        Text(title).tag(value)
                    }
                }
                .pickerStyle(.menu)
                Spacer()
                Picker("Период", selection: $vm.period) {
                    ForEach(TreatGiftsViewModel.Period.allCases, id: \.self) { p in
                        Text(p.title).tag(p)
                    }
                }
                .pickerStyle(.menu)
            }
        }
    }

    private func summaryRow(_ title: String, _ qty: Decimal?, _ amount: Decimal?) -> some View {
        HStack {
            Text(title).font(.subheadline).foregroundColor(Brand.text)
            Spacer()
            Text("\(QtyFmt.qty(qty)) шт · \(Money.rub(amount))")
                .font(.subheadline.weight(.semibold)).foregroundColor(Brand.text)
        }
        .accessibilityElement(children: .combine)
    }

    private func giftRow(_ g: TreatGiftItem) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(g.productName ?? "—").font(.subheadline.weight(.semibold)).foregroundColor(Brand.text)
                    Text("\(TreatGiftLabels.kind(g.kind)) · \(QtyFmt.qty(g.qtyTotal)) шт · \(Money.rub(g.total))")
                        .font(.caption).foregroundColor(Brand.muted)
                }
                Spacer(minLength: 8)
                StatusBadge(text: TreatGiftLabels.status(g.status), color: statusColor(g.status))
            }
            if let left = g.qtyLeft, left > 0, g.status == "active" {
                Text("Осталось: \(QtyFmt.qty(left)) шт").font(.caption).foregroundColor(Brand.muted)
            }
            if let phone = g.recipientPhoneMasked, !phone.isEmpty {
                Text("Получатель: \(phone)").font(.caption).foregroundColor(Brand.muted)
            }
            if let giver = g.giverName, !giver.isEmpty {
                Text("От кого: \(giver)").font(.caption).foregroundColor(Brand.muted)
            }
            Text("Продан \(DateFmt.short(g.createdAt)) · до \(DateFmt.short(g.expiresAt))")
                .font(.caption2).foregroundColor(Brand.muted)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    private func statusColor(_ s: String?) -> Color {
        switch s {
        case "active": return Brand.amber
        case "used": return Brand.green
        default: return Brand.muted
        }
    }
}
