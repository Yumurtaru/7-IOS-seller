import SwiftUI

// ============================================================================
//  Круг В: «Меркурий (ВСД)» на телефоне — входящие ВСД, гашение при приёмке,
//  черновик прихода. Сервер — routes/seller_vetis.php (право «Склад»).
//  Подключение, площадки, правила автогашения, сопоставление, складской журнал —
//  в кабинете («Открыть в кабинете» → /seller/vetis.php во встроенном браузере).
//  Тексты — общие с Android (kD_seller_texts.md, «Меркурий»). Отказы сервера — его текстом.
// ============================================================================

/// Итог действия (гашение, приход, обновление).
enum VetisActionResult {
    case ok(String)
    case failed(String)
    /// Связь прервалась — исход неизвестен (список уже перечитан).
    case ambiguous(String)
}

@MainActor
final class VetisStore: ObservableObject {
    @Published var state: VetisState?
    @Published var stateError: String?
    @Published var tab = "pending" { didSet { gen &+= 1 } }
    @Published var query = "" { didSet { gen &+= 1 } }
    @Published private(set) var docs: [VetisDoc] = []
    @Published private(set) var total = 0
    @Published private(set) var load: LoadState = .idle
    @Published private(set) var busy = false
    /// Сообщение над списком (успех / «могло выполниться»).
    @Published var notice: VetisNote?
    /// Черновик прихода, созданный последним (ссылка в сообщении).
    @Published var lastReceiptDocId: Int?
    @Published var error: String?
    /// Часы телефона для отсчёта сроков (обновляются раз в ~30 с).
    @Published private(set) var now = Date()
    /// Поправка часов телефона по server_time.
    private(set) var skew: TimeInterval = 0
    private var gen = 0
    private(set) var didInitialLoad = false
    /// Когда в списке впервые появились ВСД «отправляется в ВетИС» — частый опрос не дольше 2 минут.
    private var sendingSince: Date?

    var serverNow: Date { now.addingTimeInterval(skew) }
    var configured: Bool {
        guard let c = state?.connection else { return false }
        return c.configured && c.status != "disabled"
    }
    var counts: VetisCounts { state?.counts ?? VetisCounts() }
    var hasSending: Bool { docs.contains { $0.isSending } }
    /// Опрос каждые 4 с: есть ВСД «отправляется в ВетИС», и прошло меньше 2 минут.
    var fastPoll: Bool {
        guard hasSending, let s = sendingSince else { return false }
        return Date().timeIntervalSince(s) < 120
    }
    /// «Обновить из Меркурия» — только при проверенном подключении (иначе сервер откажет).
    var canSync: Bool { state?.connection.status == "connected" }
    var groups: [VetisTtnGroup] { VetisLogic.groups(docs) }
    var filterKey: String { tab + "\n" + query }

    func tick() { now = Date() }

    func setTab(_ t: String) {
        guard t != tab else { return }
        tab = t
        docs = []
        total = 0
        load = .loading
    }

    func loadAll() async {
        await loadState()
        if state != nil && configured { await loadDocs(silent: !docs.isEmpty) }
        didInitialLoad = true
    }

    func loadState(silent: Bool = false) async {
        do {
            let s = try await API.shared.vetisState()
            state = s
            stateError = nil
            if let k = VetisLogic.skew(serverTime: s.serverTime) { skew = k }
        } catch is CancellationError {
        } catch {
            if !silent || state == nil { stateError = VetisLogic.errorText(error) }
        }
    }

    func loadDocs(silent: Bool = false) async {
        guard configured else { return }
        gen &+= 1
        let g = gen, t = tab, q = query
        if !silent || docs.isEmpty { load = .loading }
        do {
            let p = try await API.shared.vetisDocs(tab: t, query: q)
            guard g == gen, t == tab, q == query else { return }
            docs = p.items
            total = p.total
            if hasSending { if sendingSince == nil { sendingSince = Date() } } else { sendingSince = nil }
            if let c = p.counts { state?.counts = c }
            if let k = VetisLogic.skew(serverTime: p.serverTime) { skew = k }
            now = Date()
            load = .loaded
        } catch is CancellationError {
            if g == gen, load == .loading { load = docs.isEmpty ? .idle : .loaded }
        } catch {
            guard g == gen else { return }
            load = .failed(VetisLogic.errorText(error))
        }
    }

    // ── Действия ─────────────────────────────────────────────────────────────

    /// Гашение. После ответа (и после обрыва) список перечитывается.
    func clear(_ req: VetisClearRequest, okWord: String) async -> VetisActionResult {
        guard !busy else { return .failed("Подождите — предыдущее действие ещё выполняется") }
        // Без сети запрос не уйдёт — честно «нет соединения», а не «могло выполниться».
        if NetworkMonitor.shared.isOffline { return .failed(APIError.network.localizedDescription) }
        busy = true
        defer { busy = false }
        sendingSince = nil   // новое гашение — снова частый опрос
        do {
            let r = try await API.shared.vetisClear(req)
            if let c = r.counts { state?.counts = c }
            let s = VetisLogic.summarize(r, okWord: okWord)
            await loadDocs(silent: true)
            return s.isError ? .failed(s.text) : .ok(s.text)
        } catch {
            await loadDocs(silent: true)
            if error is CancellationError || VetisLogic.isAmbiguous(error) { return .ambiguous(VetisLogic.ambiguousClear) }
            return .failed(VetisLogic.errorText(error))
        }
    }

    /// «Принять полностью» одного ВСД, выбранных или всей ТТН (ttnKey — только для накладной).
    func acceptAll(_ docs: [VetisDoc], ttnKey: String? = nil) async -> VetisActionResult {
        var req = VetisClearRequest(mode: "accept_all", docIds: docs.map { $0.id })
        if docs.count > 1, VetisLogic.isTtnKey(ttnKey) { req.ttnKey = ttnKey }
        return await clear(req, okWord: "Погашено")
    }

    /// Черновик прихода на склад из ВСД.
    func receipt(ids: [Int], skipUnmapped: Bool) async -> VetisActionResult {
        guard !busy else { return .failed("Подождите — предыдущее действие ещё выполняется") }
        // Без сети запрос не уйдёт — честно «нет соединения», а не «могло выполниться».
        if NetworkMonitor.shared.isOffline { return .failed(APIError.network.localizedDescription) }
        busy = true
        defer { busy = false }
        do {
            let r = try await API.shared.vetisReceipt(docIds: ids, skipUnmapped: skipUnmapped)
            var text = "Черновик прихода № \(r.docId) создан (позиций: \(r.lines)). Откройте «Документы», укажите цены и проведите."
            if !r.skipped.isEmpty {
                text += " Пропущены: \(r.skipped.prefix(5).joined(separator: "; "))."
            }
            if !r.unmapped.isEmpty {
                text += " Не сопоставлены: \(r.unmapped.prefix(5).joined(separator: ", "))."
            }
            lastReceiptDocId = r.docId > 0 ? r.docId : nil
            await loadDocs(silent: true)
            return .ok(text)
        } catch {
            await loadDocs(silent: true)
            if error is CancellationError || VetisLogic.isAmbiguous(error) { return .ambiguous(VetisLogic.ambiguousReceipt) }
            return .failed(VetisLogic.errorText(error))
        }
    }

    /// «Обновить из Меркурия»: запросить новые ВСД сейчас.
    func sync() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let r = try await API.shared.vetisSync()
            if let c = r.counts { state?.counts = c }
            say(.ok, "Запрос отправлен в ВетИС. Новые документы появятся через несколько секунд.")
        } catch {
            self.error = VetisLogic.errorText(error)
        }
        await loadState(silent: true)
        await loadDocs(silent: true)
    }

    /// Показать итог действия: успех и «могло выполниться» — сообщением над списком, отказ — окном.
    func show(_ r: VetisActionResult) {
        switch r {
        case .ok(let t): say(.ok, t)
        case .ambiguous(let t): say(.warn, t)
        case .failed(let t): error = t
        }
    }

    func say(_ tone: VetisTone, _ text: String) {
        notice = VetisNote(id: UUID().uuidString, tone: tone, text: text)
        UIAccessibility.post(notification: .announcement, argument: text)
    }
}

extension VetisTone {
    var color: Color {
        switch self {
        case .ok: return Brand.green
        case .warn: return Brand.amber
        case .bad: return Brand.red
        case .neutral: return Brand.muted
        }
    }
}

/// Цель листа «Принять частично» / «Вернуть» из списка: id — ВСД и режим (стабильный).
struct VetisClearTarget: Identifiable {
    let doc: VetisDoc
    let mode: String
    var id: String { "\(doc.id)-\(mode)" }
}

/// Цель листа «Приход на склад»: id — список ВСД (стабильный, лист не мигает).
struct VetisReceiptTarget: Identifiable {
    let docIds: [Int]
    var id: String { docIds.map(String.init).joined(separator: ",") }
}

// ── Экран раздела ────────────────────────────────────────────────────────────

struct VetisView: View {
    @StateObject private var store = VetisStore()
    @State private var link: PayLink?
    @State private var confirmDoc: VetisDoc?
    @State private var confirmGroup: VetisTtnGroup?
    @State private var receiptTarget: VetisReceiptTarget?
    @State private var clearTarget: VetisClearTarget?

    var body: some View {
        content
            .background(Brand.bg.ignoresSafeArea())
            .navigationTitle("Меркурий (ВСД)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .primaryAction) { menu }
            }
            .task(id: store.filterKey) { await runLoop() }
            .errorAlert($store.error)
            .confirmationDialog("Принять ВСД полностью?", isPresented: Binding(
                get: { confirmDoc != nil }, set: { if !$0 { confirmDoc = nil } }
            ), titleVisibility: .visible, presenting: confirmDoc) { d in
                Button("Принять и погасить") { accept([d], ttnKey: nil) }
                Button("Отмена", role: .cancel) { confirmDoc = nil }
            } message: { d in
                Text(acceptMessage(d))
            }
            .confirmationDialog("Погасить всю ТТН?", isPresented: Binding(
                get: { confirmGroup != nil }, set: { if !$0 { confirmGroup = nil } }
            ), titleVisibility: .visible, presenting: confirmGroup) { g in
                Button("Погасить \(g.clearable.count)") { accept(g.clearable, ttnKey: g.clearable.first?.ttn?.key) }
                Button("Отмена", role: .cancel) { confirmGroup = nil }
            } message: { g in
                Text(groupMessage(g))
            }
            .sheet(item: $receiptTarget) { t in
                VetisReceiptSheet(target: t, store: store) { r in store.show(r) }
            }
            .sheet(item: $clearTarget) { t in
                VetisClearSheet(doc: t.doc, mode: t.mode, store: store) { r in store.show(r) }
            }
            .sheet(item: $link) { l in
                SafariView(url: l.url).ignoresSafeArea()
            }
    }

    @ViewBuilder
    private var content: some View {
        if store.state == nil {
            if let e = store.stateError {
                ErrorBanner(message: e, retry: { reloadAll() })
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView().controlSize(.large)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else if !store.configured {
            ScrollView {
                EmptyState(icon: "checkmark.shield", title: "Меркурий не подключён.",
                           subtitle: "Подключение и настройки делает владелец в веб-кабинете.",
                           actionTitle: "Открыть в кабинете", action: { openCabinet() })
                    .padding(.horizontal, 16)
            }
            .refreshable { await store.loadAll() }
        } else {
            list
        }
    }

    private var list: some View {
        List {
            if let n = store.notice {
                Section {
                    Text(n.text)
                        .font(.footnote.weight(.semibold))
                        .foregroundColor(n.tone.color)
                        .fixedSize(horizontal: false, vertical: true)
                    if n.tone == .ok, store.lastReceiptDocId != nil, Session.shared.can("documents") {
                        NavigationLink { DocumentsView() } label: {
                            Label("К документам", systemImage: "doc.text")
                        }
                    }
                }
                .listRowBackground(Brand.card)
            }
            notesSection
            tabsSection
            docsSections
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .searchable(text: $store.query, placement: .navigationBarDrawer(displayMode: .automatic),
                    prompt: "Поиск: продукция, поставщик, ТТН, партия")
        .refreshable { await store.loadAll() }
    }

    @ViewBuilder
    private var notesSection: some View {
        if let st = store.state {
            let notes = VetisLogic.notes(st)
            if !notes.isEmpty {
                Section {
                    ForEach(notes) { n in
                        Label {
                            Text(n.text).font(.footnote).foregroundColor(Brand.text)
                                .fixedSize(horizontal: false, vertical: true)
                        } icon: {
                            Image(systemName: n.tone == .bad ? "exclamationmark.octagon.fill" : "exclamationmark.triangle.fill")
                                .foregroundColor(n.tone.color)
                        }
                    }
                }
                .listRowBackground(Brand.card)
            }
        }
    }

    private var tabsSection: some View {
        Section {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    FilterChip(title: "К гашению", selected: store.tab == "pending", badge: store.counts.pending) { store.setTab("pending") }
                    FilterChip(title: "С ошибками", selected: store.tab == "error", badge: store.counts.errors) { store.setTab("error") }
                    FilterChip(title: "Погашенные", selected: store.tab == "done") { store.setTab("done") }
                    FilterChip(title: "Все", selected: store.tab == "all") { store.setTab("all") }
                }
                .padding(.vertical, 2)
            }
            .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
            Text(countersLine)
                .font(.caption)
                .foregroundColor(Brand.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .listRowBackground(Brand.card)
    }

    private var countersLine: String {
        let c = store.counts
        var parts = ["ждут гашения: \(c.pending)", "меньше 6 часов: \(c.soon)", "просрочено: \(c.overdue)",
                     "с ошибками: \(c.errors)", "погашено сегодня: \(c.clearedToday)"]
        if c.autoWait > 0 { parts.append("ждут автогашения: \(c.autoWait)") }
        return parts.joined(separator: " · ").capitalizedFirst
    }

    @ViewBuilder
    private var docsSections: some View {
        if store.docs.isEmpty {
            Section {
                switch store.load {
                case .loading, .idle:
                    HStack { Spacer(); ProgressView(); Spacer() }
                case .failed(let msg):
                    Button { reloadDocs() } label: {
                        Text("\(msg) · Повторить").font(.footnote).foregroundColor(Brand.red)
                    }
                case .loaded:
                    VStack(spacing: 6) {
                        Text(emptyTitle).font(.headline).foregroundColor(Brand.text)
                        Text(emptySubtitle).font(.subheadline).foregroundColor(Brand.muted)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
                }
            }
            .listRowBackground(Brand.card)
        } else {
            if case .failed(let msg) = store.load {
                Section {
                    Button { reloadDocs() } label: {
                        Text("Не обновилось: \(msg) · Повторить").font(.footnote).foregroundColor(Brand.red)
                    }
                }
                .listRowBackground(Brand.card)
            }
            ForEach(store.groups) { g in
                groupSection(g)
            }
            if store.total > store.docs.count {
                Section {
                    Text("Показано \(store.docs.count) из \(store.total) — уточните поиск.")
                        .font(.footnote).foregroundColor(Brand.muted)
                }
                .listRowBackground(Brand.card)
            }
        }
    }

    private var emptyTitle: String {
        switch store.tab {
        case "pending": return "Нет ВСД к гашению"
        case "error": return "Ошибок нет"
        default: return "Пока пусто"
        }
    }

    private var emptySubtitle: String {
        if !store.query.isEmpty { return "По вашему запросу ничего нет." }
        switch store.tab {
        case "pending": return "Новые документы появятся здесь сами — мы запрашиваем их у ВетИС в фоне."
        case "error": return "Все отправленные ВСД приняты ВетИС."
        default: return "Здесь появятся погашенные документы."
        }
    }

    private func groupSection(_ g: VetisTtnGroup) -> some View {
        let first = g.docs.first
        let clearable = g.clearable
        let receiptable = g.receiptable
        return Section {
            ForEach(g.docs) { d in
                NavigationLink {
                    VetisDocView(docId: d.id, store: store)
                } label: {
                    VetisDocRow(doc: d, now: store.serverNow)
                }
                .swipeActions(edge: .leading, allowsFullSwipe: false) {
                    if d.canClear {
                        Button { confirmDoc = d } label: { Label("Принять", systemImage: "checkmark") }
                            .tint(Brand.green)
                    }
                }
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    if d.canClear {
                        Button { clearTarget = VetisClearTarget(doc: d, mode: "return_all") } label: {
                            Label("Вернуть", systemImage: "arrow.uturn.backward")
                        }
                        .tint(Brand.red)
                        Button { clearTarget = VetisClearTarget(doc: d, mode: "partial") } label: {
                            Label("Частично", systemImage: "scalemass")
                        }
                        .tint(Brand.amber)
                    }
                }
                .contextMenu {
                    if d.canClear {
                        Button { confirmDoc = d } label: { Label("Принять", systemImage: "checkmark") }
                        Button { clearTarget = VetisClearTarget(doc: d, mode: "partial") } label: {
                            Label("Частично", systemImage: "scalemass")
                        }
                        Button(role: .destructive) { clearTarget = VetisClearTarget(doc: d, mode: "return_all") } label: {
                            Label("Вернуть", systemImage: "arrow.uturn.backward")
                        }
                    }
                }
            }
            if clearable.count > 1 {
                Button { confirmGroup = g } label: {
                    Label("Погасить всю ТТН (\(clearable.count))", systemImage: "checkmark.circle")
                }
                .disabled(store.busy)
            }
            if !receiptable.isEmpty {
                Button { receiptTarget = VetisReceiptTarget(docIds: receiptable.map { $0.id }) } label: {
                    Label("Приход на склад", systemImage: "shippingbox")
                }
                .disabled(store.busy)
            }
        } header: {
            VStack(alignment: .leading, spacing: 2) {
                Text(first?.supplier?.name ?? "Поставщик")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(Brand.text)
                Text(groupSubtitle(g))
                    .font(.caption)
                    .foregroundColor(Brand.muted)
            }
            .textCase(nil)
            .accessibilityElement(children: .combine)
        }
        .listRowBackground(Brand.card)
    }

    private func groupSubtitle(_ g: VetisTtnGroup) -> String {
        let f = g.docs.first
        var s = "\(VetisLogic.ttnTitle(f?.ttn)) · \(g.docs.count) поз."
        if let v = f?.vehicleNumber?.trimmingCharacters(in: .whitespaces), !v.isEmpty { s += " · ТС \(v)" }
        return s
    }

    private var menu: some View {
        Menu {
            if store.canSync {
                Button { Task { @MainActor in await store.sync() } } label: {
                    Label("Обновить из Меркурия", systemImage: "arrow.clockwise")
                }
                .disabled(store.busy)
            }
            Button { openCabinet() } label: {
                Label("Открыть в кабинете", systemImage: "safari")
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .accessibilityLabel("Действия Меркурия")
    }

    // ── Действия ─────────────────────────────────────────────────────────────

    private func acceptMessage(_ d: VetisDoc) -> String {
        let name = d.productName ?? "Продукция"
        let vol = VetisLogic.volUnit(d.volume, d.unit)
        let sup = d.supplier?.name ?? "поставщика"
        return "\(name) — \(vol) от «\(sup)». Перед гашением мы перепроверим статус ВСД в Меркурии. Отменить гашение нельзя."
    }

    private func groupMessage(_ g: VetisTtnGroup) -> String {
        let f = g.clearable.first
        let head = "\(f?.supplier?.name ?? "Поставщик"), \(VetisLogic.ttnShort(f?.ttn))."
        let body = "Все ВСД накладной (\(g.clearable.count)) будут приняты полностью. Если что-то пришло не полностью — нажмите «Отмена» и примите позиции по отдельности."
        return "\(head) \(body)\n\n\(VetisLogic.docList(g.clearable))"
    }

    private func accept(_ docs: [VetisDoc], ttnKey: String?) {
        confirmDoc = nil
        confirmGroup = nil
        guard !docs.isEmpty else { return }
        let s = store
        Task { @MainActor in
            let r = await s.acceptAll(docs, ttnKey: ttnKey)
            s.show(r)
        }
    }

    private func openCabinet() {
        if let u = VetisLogic.cabinetURL { link = PayLink(url: u) }
    }

    private func reloadAll() {
        let s = store
        Task { @MainActor in await s.loadAll() }
    }

    private func reloadDocs() {
        let s = store
        Task { @MainActor in await s.loadDocs() }
    }

    /// Первая загрузка; смена вкладки/поиска — с паузой 0,35 с (ввод не дёргает сервер на каждую букву).
    /// Дальше — опрос: каждые 4 с, пока есть ВСД «отправляется в ВетИС», иначе раз в ~30 с.
    private func runLoop() async {
        if store.didInitialLoad {
            try? await Task.sleep(nanoseconds: 350_000_000)
            if Task.isCancelled { return }
            await store.loadDocs(silent: !store.docs.isEmpty)
        } else {
            await store.loadAll()
        }
        var ticks = 0
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if Task.isCancelled { break }
            ticks += 1
            let slow = ticks % 8 == 0
            if slow { store.tick() }
            guard store.configured, !store.busy else { continue }
            if store.fastPoll || slow { await store.loadDocs(silent: true) }
            if ticks % 15 == 0 { await store.loadState(silent: true) }
        }
    }
}

private extension String {
    /// Первая буква — заглавная («Ждут гашения: 3 · …»).
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

// ── Строка ВСД ───────────────────────────────────────────────────────────────

struct VetisDocRow: View {
    let doc: VetisDoc
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(doc.productName ?? "Продукция")
                .font(.subheadline.weight(.semibold))
                .foregroundColor(Brand.text)
            Text(VetisLogic.volumeLine(doc))
                .font(.subheadline)
                .foregroundColor(Brand.text)
            if !datesLine.isEmpty {
                Text(datesLine).font(.caption).foregroundColor(Brand.muted)
            }
            chips
            if let e = doc.lastError, !e.isEmpty {
                Text(e).font(.caption).foregroundColor(Brand.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let line = clearedLine {
                Text(line).font(.caption).foregroundColor(Brand.muted)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    private var datesLine: String {
        var parts: [String] = []
        let p = VetisLogic.day(doc.prodDate), e = VetisLogic.day(doc.expDate)
        if !p.isEmpty { parts.append("произв. \(p)") }
        if !e.isEmpty { parts.append("годен до \(e)") }
        if let b = doc.batchId, !b.isEmpty { parts.append("партия \(b)") }
        return parts.joined(separator: " · ")
    }

    private var clearedLine: String? {
        if let at = doc.clearedAt, !at.isEmpty {
            let who = (doc.clearedBy ?? "").isEmpty ? "" : ", \(doc.clearedBy ?? "")"
            return "Погашен \(DateFmt.short(at))\(who)"
        }
        if doc.canClear && doc.opState == "none", let a = doc.autoAt, !a.isEmpty {
            return "Автогашение \(DateFmt.short(a))"
        }
        return nil
    }

    @ViewBuilder
    private var chips: some View {
        let state = VetisLogic.stateChip(doc)
        let dl = (doc.canClear || doc.isSending) ? VetisLogic.deadline(doc.deadlineAt, now: now) : nil
        if state != nil || dl != nil || doc.transshipment || !doc.mapped {
            WrapHStack(spacing: 6) {
                if let s = state { StatusBadge(text: s.text, color: s.tone.color) }
                if let d = dl { StatusBadge(text: d.text, color: d.tone.color) }
                if doc.transshipment { StatusBadge(text: "перегрузка ТС", color: Brand.amber) }
                if !doc.mapped { StatusBadge(text: "не сопоставлено", color: Brand.muted) }
            }
        }
    }
}
