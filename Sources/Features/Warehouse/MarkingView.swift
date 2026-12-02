import SwiftUI
import UIKit

// ============================================================================
//  Круг В, п. 8: «Честный ЗНАК» на телефоне (routes/seller_marking.php, право «Склад»).
//  Что умеет телефон: проверить код маркировки камерой (DataMatrix) или вставкой,
//  краны и кеги («Кега закончилась», краны, «Поставить кегу» — черновик документа).
//  Чего телефон НЕ умеет: вход в ГИС МТ и подпись документов — это УКЭП через
//  плагин в браузере на компьютере. Для них — «Открыть в кабинете».
//  Тексты — как в кабинете (seller-marking.js) и на Android (kD_seller_texts.md).
// ============================================================================

@MainActor
final class MarkingModel: ObservableObject {
    @Published var state: MarkingStateResponse?
    @Published var stateError: String?
    @Published var checked: [MarkingCheckItem] = []
    @Published private(set) var pendingChecks = 0
    @Published var checkNote: String?
    @Published var taps: MarkingTapsResponse?
    @Published var tapsState: LoadState = .idle
    @Published var busy = false
    @Published var notice: String?
    @Published var error: String?
    @Published var docs: [MarkingDocShort] = []
    @Published var docsState: LoadState = .idle
    @Published var docsGroup = "queue"
    @Published var docsHasMore = false
    @Published var loadingMoreDocs = false
    @Published var refreshingDoc: Int?
    private var docsPage = 1

    var checking: Bool { pendingChecks > 0 }
    var canSign: Bool { state?.canSign == true }

    /// Другая точка — чужие результаты проверки и краны не показываем.
    func resetForShop() {
        state = nil
        stateError = nil
        checked = []
        checkNote = nil
        taps = nil
        tapsState = .idle
        notice = nil
        docs = []
        docsState = .idle
        docsHasMore = false
        docsPage = 1
    }

    func loadState() async {
        do {
            state = try await API.shared.markingState()
            stateError = nil
        } catch is CancellationError {
            // Ушли с экрана — ничего не показываем.
        } catch {
            stateError = MarkingModel.loadErrorText(error)
        }
    }

    // ── Проверка кодов ───────────────────────────────────────────────────────

    /// Несколько проверок подряд (скан за сканом) допустимы: каждая добавляет свои строки наверх.
    func check(_ codes: [String], force: Bool) async {
        let list = codes.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !list.isEmpty else { return }
        pendingChecks += 1
        defer { pendingChecks -= 1 }
        do {
            let r = try await API.shared.markingCheck(codes: Array(list.prefix(500)), force: force)
            checked = MarkingLogic.merge(r.items, into: checked, key: { $0.cis })
            checkNote = (r.apiError ?? "").isEmpty ? nil : r.apiError
            UIAccessibility.post(notification: .announcement, argument: announce(r.items))
        } catch is CancellationError {
            // Отмена — молча.
        } catch {
            self.error = API.userText(error)
        }
    }

    /// VoiceOver: вердикт последнего проверенного кода.
    private func announce(_ items: [MarkingCheckItem]) -> String {
        guard let last = items.last else { return "" }
        return "\(last.title): \(last.verdictText ?? MarkingLogic.verdictCountName(last.verdict))"
    }

    func recheckAll() async {
        let codes = checked.filter { $0.verdict != "invalid" }.map { $0.cis }
        await check(Array(codes.prefix(MarkingLogic.keepChecked)), force: true)
    }

    func clearChecked() {
        checked = []
        checkNote = nil
    }

    // ── Краны и кеги ─────────────────────────────────────────────────────────

    func loadTaps() async {
        if taps == nil { tapsState = .loading }
        do {
            taps = try await API.shared.markingTaps()
            tapsState = .loaded
        } catch is CancellationError {
            if tapsState == .loading { tapsState = .idle }
        } catch {
            tapsState = .failed(MarkingModel.loadErrorText(error))
        }
    }

    func finishKeg(_ keg: MarkingKeg) async {
        guard !busy, keg.id > 0 else { return }
        busy = true
        defer { busy = false }
        do {
            try await API.shared.markingKegFinish(id: keg.id)
            flash("Кега снята с крана")
        } catch {
            self.error = MarkingModel.outcomeUnknown(error)
                ? "Связь прервалась — отметка могла сохраниться. Обновили список: проверьте кегу, повтор безопасен."
                : API.userText(error)
        }
        await loadTaps()
        await loadState()
    }

    func addTap(_ name: String) async {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !busy, !n.isEmpty else { return }
        busy = true
        defer { busy = false }
        do {
            _ = try await API.shared.markingTapCreate(name: n)
            flash("Кран добавлен")
        } catch {
            self.error = MarkingModel.outcomeUnknown(error)
                ? "Связь прервалась — кран мог добавиться. Обновите список."
                : API.userText(error)
        }
        await loadTaps()
    }

    func renameTap(_ tap: MarkingTap, to name: String) async {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !busy, !n.isEmpty, tap.id > 0 else { return }
        busy = true
        defer { busy = false }
        do {
            _ = try await API.shared.markingTapRename(id: tap.id, name: n)
            flash("Сохранено")
        } catch {
            self.error = API.userText(error)
        }
        await loadTaps()
    }

    func deleteTap(_ tap: MarkingTap) async {
        guard !busy, tap.id > 0 else { return }
        busy = true
        defer { busy = false }
        do {
            try await API.shared.markingTapDelete(id: tap.id)
            flash("Кран убран")
        } catch {
            self.error = API.userText(error)
        }
        await loadTaps()
    }

    /// Короткое подтверждение сверху списка (и голосом для VoiceOver).
    func flash(_ text: String) {
        notice = text
        UIAccessibility.post(notification: .announcement, argument: text)
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard let self else { return }
            if self.notice == text { self.notice = nil }
        }
    }

    // ── Документы (только просмотр) ──────────────────────────────────────────

    func loadDocs() async {
        let group = docsGroup
        if docs.isEmpty { docsState = .loading }
        do {
            let p = try await API.shared.markingDocs(group: group, page: 1)
            guard group == docsGroup else { return }   // пока шёл ответ, выбрали другой чип
            docs = p.items
            docsPage = 1
            docsHasMore = p.items.count < (p.total ?? 0)
            docsState = .loaded
        } catch is CancellationError {
            if docsState == .loading { docsState = .idle }
        } catch {
            guard group == docsGroup else { return }
            docsState = .failed(MarkingModel.loadErrorText(error))
        }
    }

    func selectDocsGroup(_ group: String) async {
        guard group != docsGroup else { return }
        docsGroup = group
        docs = []
        docsHasMore = false
        await loadDocs()
    }

    func moreDocs() async {
        guard docsHasMore, !loadingMoreDocs else { return }
        let group = docsGroup
        loadingMoreDocs = true
        defer { loadingMoreDocs = false }
        do {
            let p = try await API.shared.markingDocs(group: group, page: docsPage + 1)
            guard group == docsGroup else { return }
            let known = Set(docs.map { $0.id })
            docs.append(contentsOf: p.items.filter { !known.contains($0.id) })
            docsPage += 1
            docsHasMore = !p.items.isEmpty && docs.count < (p.total ?? 0)
        } catch {
            // «Показать ещё» останется — можно нажать снова.
        }
    }

    /// «Обновить статус» документа, который проверяет ЧЗ (POST documents/{id}/refresh).
    func refreshDoc(_ doc: MarkingDocShort) async {
        guard refreshingDoc == nil, doc.id > 0 else { return }
        refreshingDoc = doc.id
        defer { refreshingDoc = nil }
        do {
            let r = try await API.shared.markingDocRefresh(id: doc.id)
            if let d = r.doc, let i = docs.firstIndex(where: { $0.id == d.id }) { docs[i] = d }
        } catch {
            self.error = MarkingModel.actionErrorText(error)
            if (error as? APIDetailedError)?.code == "crpt_auth" { await loadState() }
        }
    }

    // ── Тексты ошибок ────────────────────────────────────────────────────────

    static let loginText = "Нужно войти в Честный ЗНАК — это делается в кабинете с электронной подписью."

    /// Загрузка разделов: 403 — нет права «Склад», 404 — старый сайт без ручек, crpt_auth — вход.
    static func loadErrorText(_ error: Error) -> String {
        if let e = error as? APIDetailedError {
            if e.code == "crpt_auth" { return loginText }
            if e.status == 403 { return "Раздел «Честный ЗНАК» доступен с правом «Остатки и склады» — обратитесь к владельцу" }
            if e.status == 404 && (e.code == nil || e.code == "no_route") {
                return "Раздел «Честный ЗНАК» появится после обновления сайта"
            }
        }
        return API.userText(error)
    }

    /// Действие: вход в ЧЗ — своими словами, остальное — текст сервера.
    static func actionErrorText(_ error: Error) -> String {
        if let e = error as? APIDetailedError, e.code == "crpt_auth" { return loginText }
        return API.userText(error)
    }

    /// Ответа сервера нет (обрыв, таймаут, 5xx) — действие могло выполниться.
    static func outcomeUnknown(_ error: Error) -> Bool {
        if let e = error as? APIError {
            switch e {
            case .network, .timeout: return true
            case .http(let c): return c >= 500
            default: return false
            }
        }
        if let e = error as? APIDetailedError { return e.status >= 500 }
        return error is URLError
    }
}

/// Цвет и значок вердикта / статуса по виду сервера (ok, warn, danger, info, neutral).
enum MarkingKindStyle {
    static func color(_ kind: String?) -> Color {
        switch kind {
        case "ok": return Brand.green
        case "warn": return Brand.amber
        case "danger": return Brand.red
        case "info": return Color.blue
        default: return Brand.muted
        }
    }

    static func icon(_ kind: String?) -> String {
        switch kind {
        case "ok": return "checkmark.circle.fill"
        case "warn": return "exclamationmark.triangle.fill"
        case "danger": return "xmark.octagon.fill"
        case "info": return "info.circle.fill"
        default: return "circle"
        }
    }
}

struct MarkingView: View {
    @EnvironmentObject var session: Session
    @StateObject private var vm = MarkingModel()
    @State private var tab: Int
    @State private var cabinet: PayLink?

    /// startTab: 0 — «Проверка кода» (меню), 2 — «Документы» (push о документе ЧЗ).
    init(startTab: Int = 0) {
        _tab = State(initialValue: startTab)
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("Раздел", selection: $tab) {
                Text("Проверка кода").tag(0)
                Text("Кеги и краны").tag(1)
                Text("Документы").tag(2)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16).padding(.vertical, 8)
            if tab == 0 {
                MarkingCheckTab(vm: vm, openCabinet: openCabinet)
            } else if tab == 1 {
                MarkingKegsTab(vm: vm, openCabinet: openCabinet)
            } else {
                MarkingDocsTab(vm: vm, openCabinet: openCabinet)
            }
        }
        .background(Brand.bg.ignoresSafeArea())
        .navigationTitle("Честный ЗНАК")
        .navigationBarTitleDisplayMode(.inline)
        .task { if vm.state == nil { await vm.loadState() } }
        .onChange(of: session.activeShopId) { _ in shopChanged() }
        .sheet(item: $cabinet) { l in
            SafariView(url: l.url).ignoresSafeArea()
        }
        .errorAlert($vm.error)
    }

    private func openCabinet(_ tabName: String) {
        if let u = API.markingCabinetURL(tab: tabName) { cabinet = PayLink(url: u) }
    }

    private func shopChanged() {
        vm.resetForShop()
        let current = tab
        Task { @MainActor in
            await vm.loadState()
            if current == 1 { await vm.loadTaps() }
            if current == 2 { await vm.loadDocs() }
        }
    }
}

/// Шапка обеих вкладок: вход в ГИС МТ, сводка, документы на подпись.
struct MarkingStatusSection: View {
    @ObservedObject var vm: MarkingModel
    let openCabinet: (String) -> Void

    var body: some View {
        Section {
            connRow
            if let s = vm.state?.stats {
                statsRows(s)
            }
        }
        .listRowBackground(Brand.card)
    }

    @ViewBuilder
    private var connRow: some View {
        if let st = vm.state?.state {
            if st.connected == true {
                Label("Вход в Честный ЗНАК выполнен до \(st.expiresHm ?? "")", systemImage: "checkmark.seal.fill")
                    .font(.subheadline)
                    .foregroundColor(Brand.green)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Вход в Честный ЗНАК не выполнен — покажем только сохранённые сведения. Войти можно в кабинете: нужна электронная подпись.")
                        .font(.subheadline)
                        .foregroundColor(Brand.text)
                    Button("Открыть в кабинете") { openCabinet("conn") }
                        .buttonStyle(.bordered)
                        .tint(Brand.accent)
                        .accessibilityHint(PriceTagsLink.hint)
                }
                .padding(.vertical, 2)
            }
        } else if let e = vm.stateError {
            Text(e).font(.footnote).foregroundColor(Brand.red)
        } else {
            ProgressView()
        }
    }

    @ViewBuilder
    private func statsRows(_ s: MarkingStats) -> some View {
        Text("В учёте: \(s.inStock ?? 0) · Кег на кранах: \(s.kegsOnTap ?? 0) · Проданы на кассе: \(s.sold ?? 0)")
            .font(.footnote)
            .foregroundColor(Brand.muted)
        if (s.overdue ?? 0) > 0 {
            Text("Срок вывода из оборота вышел: \(s.overdue ?? 0)")
                .font(.footnote.weight(.semibold))
                .foregroundColor(Brand.red)
        }
        if (s.dueSoon ?? 0) > 0 {
            Text("Вывести сегодня-завтра: \(s.dueSoon ?? 0)")
                .font(.footnote.weight(.semibold))
                .foregroundColor(Brand.amber)
        }
        if (s.problem ?? 0) > 0 {
            Text("Требуют внимания: \(s.problem ?? 0)")
                .font(.footnote.weight(.semibold))
                .foregroundColor(Brand.amber)
        }
        if s.draftDocs > 0 {
            Text("Ждут подписи: \(s.draftDocs)")
                .font(.footnote.weight(.semibold))
                .foregroundColor(Brand.amber)
        }
    }
}

// ── Вкладка «Проверка кода» ──────────────────────────────────────────────────

struct MarkingCheckTab: View {
    @ObservedObject var vm: MarkingModel
    let openCabinet: (String) -> Void
    @State private var showScanner = false
    @State private var pasted = ""

    var body: some View {
        List {
            MarkingStatusSection(vm: vm, openCabinet: openCabinet)
            inputSection
            if let note = vm.checkNote {
                Section {
                    Text(note).font(.footnote).foregroundColor(Brand.amber)
                }
                .listRowBackground(Brand.card)
            }
            resultsSection
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .fullScreenCover(isPresented: $showScanner) {
            BarcodeScannerScreen(onScan: scanned, markingMode: true)
        }
    }

    private var inputSection: some View {
        Section {
            Button {
                showScanner = true
            } label: {
                Label("Сканировать камерой", systemImage: "barcode.viewfinder")
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.borderedProminent)
            .tint(Brand.accent)
            .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
            TextField("Код маркировки", text: $pasted, axis: .vertical)
                .lineLimit(1...4)
                .font(.callout.monospaced())
                .autocorrectionDisabled(true)
                .textInputAutocapitalization(.never)
            HStack {
                Button("Проверить") { submitPasted() }
                    .buttonStyle(.bordered)
                    .tint(Brand.accent)
                    .disabled(pasted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Spacer()
                if vm.checking {
                    ProgressView()
                        .accessibilityLabel("Проверяем")
                }
            }
        } footer: {
            Text("Отсканируйте DataMatrix камерой или вставьте код. Покажем статус в ГИС МТ, владельца, срок годности и можно ли выводить.")
        }
        .listRowBackground(Brand.card)
    }

    @ViewBuilder
    private var resultsSection: some View {
        if vm.checked.isEmpty {
            Section {
                EmptyState(icon: "barcode", title: "Пока ничего не проверяли",
                           subtitle: "Отсканируйте первый код — результат появится здесь.")
            }
            .listRowBackground(Brand.card)
        } else {
            Section {
                countsRow
                HStack(spacing: 12) {
                    Button("Проверить заново") { recheck() }
                        .buttonStyle(.bordered)
                        .disabled(vm.checking)
                    Button("Очистить список") { vm.clearChecked() }
                        .buttonStyle(.bordered)
                        .tint(Brand.red)
                    Spacer(minLength: 0)
                }
                ForEach(vm.checked) { item in
                    MarkingCheckRow(item: item)
                }
            } header: {
                Text("Проверено: \(vm.checked.count)")
            }
            .listRowBackground(Brand.card)
        }
    }

    private var countsRow: some View {
        let counts = MarkingLogic.counts(vm.checked.map { $0.verdict })
        return WrapHStack(spacing: 6, lineSpacing: 6) {
            ForEach(counts, id: \.verdict) { c in
                StatusBadge(text: "\(c.count) \(MarkingLogic.verdictCountName(c.verdict))",
                            color: MarkingKindStyle.color(MarkingLogic.verdictCountKind(c.verdict)))
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func scanned(_ r: BarcodeScanResult) {
        let code = r.value
        Task { @MainActor in await vm.check([code], force: false) }
    }

    private func submitPasted() {
        let lines = pasted.components(separatedBy: .newlines)
        pasted = ""
        Task { @MainActor in await vm.check(lines, force: false) }
    }

    private func recheck() {
        Task { @MainActor in await vm.recheckAll() }
    }
}

struct MarkingCheckRow: View {
    let item: MarkingCheckItem

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(item.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(Brand.text)
                if let pg = item.pgName, !pg.isEmpty {
                    Text("· \(pg)").font(.caption).foregroundColor(Brand.muted)
                }
            }
            Label(item.verdictText ?? MarkingLogic.verdictCountName(item.verdict),
                  systemImage: MarkingKindStyle.icon(item.verdictKind))
                .font(.footnote.weight(.semibold))
                .foregroundColor(MarkingKindStyle.color(item.verdictKind))
            Text(MarkingLogic.shortCis(item.cis))
                .font(.caption.monospaced())
                .foregroundColor(Brand.muted)
                .accessibilityLabel("Код \(MarkingLogic.shortCis(item.cis))")
            if !details.isEmpty {
                Text(details).font(.caption).foregroundColor(Brand.muted)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
        .contextMenu {
            Button {
                UIPasteboard.general.string = item.cis
            } label: {
                Label("Скопировать код", systemImage: "doc.on.doc")
            }
        }
    }

    /// «владелец: X (вы) · годен до дд.мм.гггг · из кэша»
    private var details: String {
        var parts: [String] = []
        if let o = item.ownerName, !o.isEmpty {
            parts.append(item.mine == true ? "владелец: \(o) (вы)" : "владелец: \(o)")
        }
        if let e = item.expirationDate, !e.isEmpty {
            parts.append("годен до \(MarkingLogic.dmy(e))")
        }
        if item.cached == true { parts.append("из кэша") }
        return parts.joined(separator: " · ")
    }
}
