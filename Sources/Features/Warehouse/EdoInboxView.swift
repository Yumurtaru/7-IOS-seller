import SwiftUI

// ============================================================================
//  ЭДО (входящие): список УПД/УКД от поставщиков — /api/seller/edo/documents.
//  Право — «Склад» (как в кабинете). Подключение к Диадоку, загрузка XML,
//  подпись в браузере, расхождения и печать — в кабинете («Открыть в кабинете»).
// ============================================================================

/// Страница ЭДО в кабинете (встроенный браузер, вход — свой).
enum EdoCabinet {
    static func url(docId: Int? = nil) -> URL? {
        if let id = docId, id > 0 { return URL(string: API.base + "/seller/edo.php?doc=\(id)") }
        return URL(string: API.base + "/seller/edo.php")
    }
    static let hint = "Откроется кабинет в браузере — войдите, если попросит."
}

/// Цвет бейджа статуса — как в кабинете (STATUS_CLS в seller-edo.js).
enum EdoStatusStyle {
    static func color(_ s: String?) -> Color {
        switch s ?? "" {
        case "new", "signing": return .blue
        case "needs_sign", "discrepancy": return Brand.amber
        case "signed": return Brand.green
        case "rejected", "error": return Brand.red
        default: return Brand.muted
        }
    }

    /// Порядок чипов фильтра — как в кабинете.
    static let order = ["needs_sign", "new", "signing", "signed", "discrepancy", "rejected", "canceled", "imported", "error"]
}

@MainActor
final class EdoInboxModel: ObservableObject {
    @Published var state: EdoState?
    @Published var items: [EdoDoc] = []
    @Published var counts: [String: Int] = [:]
    @Published var statuses: [String: String] = [:]
    @Published var loadState: LoadState = .idle
    @Published var status = ""
    @Published var query = ""
    @Published var syncing = false
    @Published var notice: String?
    @Published var noticeIsError = false
    private var page = 1
    private var total = 0
    private var loadingMore = false
    private var gen = 0
    private var debounce: Task<Void, Never>?

    var connected: Bool { state?.account?.status == "connected" }
    var hasMore: Bool { items.count < total }

    func load() async {
        gen += 1
        let my = gen
        page = 1
        loadingMore = false
        loadState = .loading
        async let st = fetchState()
        do {
            let list = try await API.shared.edoDocuments(status: status, query: query, page: 1)
            let s = await st
            guard my == gen else { return }
            if let s { state = s }
            apply(list, append: false)
            loadState = .loaded
        } catch is CancellationError {
            _ = await st
            if my == gen { loadState = .loaded }
        } catch {
            let s = await st
            guard my == gen else { return }
            if let s { state = s }
            loadState = .failed(SellerNewErrors.text(error))
        }
    }

    private func fetchState() async -> EdoState? {
        try? await API.shared.edoState()
    }

    func loadMore() async {
        guard hasMore, !loadingMore, loadState == .loaded else { return }
        loadingMore = true
        let my = gen
        let next = page + 1
        defer { loadingMore = false }
        do {
            let list = try await API.shared.edoDocuments(status: status, query: query, page: next)
            guard my == gen else { return }
            page = next
            apply(list, append: true)
        } catch {
            // Следующая страница не пришла — подгрузим при следующей прокрутке.
        }
    }

    private func apply(_ list: EdoList, append: Bool) {
        if append {
            let have = Set(items.map { $0.id })
            items.append(contentsOf: list.items.filter { !have.contains($0.id) })
        } else {
            items = list.items
        }
        total = list.total ?? items.count
        counts = list.counts
        if !list.statuses.isEmpty { statuses = list.statuses }
    }

    func setStatus(_ s: String) {
        guard s != status else { return }
        status = s
        Task { await load() }
    }

    /// Поиск: ждём паузу в наборе 0,35 с; сам запрос не отменяем (старый ответ отбросит gen).
    func queryChanged() {
        debounce?.cancel()
        let t: Task<Void, Never> = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 350_000_000)
            if Task.isCancelled { return }
            guard let self else { return }
            Task { await self.load() }
        }
        debounce = t
    }

    func sync() async {
        guard !syncing else { return }
        syncing = true
        defer { syncing = false }
        do {
            let r = try await API.shared.edoSync()
            if let e = r.error, !e.isEmpty {
                say("Оператор ответил ошибкой: " + e, error: true)
            } else if let n = r.docs, n > 0 {
                say("Получено документов: \(n)", error: false)
            } else {
                say("Новых документов нет", error: false)
            }
            await load()
        } catch is CancellationError {
        } catch {
            say(SellerNewErrors.text(error), error: true)
        }
    }

    private func say(_ text: String, error: Bool) {
        notice = text
        noticeIsError = error
    }

    func label(_ code: String) -> String {
        if let l = statuses[code] ?? state?.statuses[code], !l.isEmpty { return l }
        return code
    }
}

struct EdoInboxView: View {
    @StateObject private var vm = EdoInboxModel()
    @State private var web: PayLink?

    var body: some View {
        List {
            bannerSection
            if let n = vm.notice {
                Section {
                    Text(n)
                        .font(.footnote)
                        .foregroundColor(vm.noticeIsError ? Brand.red : Brand.green)
                }
                .listRowBackground(Brand.card)
            }
            Section {
                filterChips
                    .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
            }
            .listRowBackground(Color.clear)
            Section {
                ForEach(vm.items) { doc in
                    NavigationLink {
                        EdoDocView(docId: doc.id, state: vm.state)
                    } label: {
                        EdoDocRow(doc: doc, statusLabel: doc.statusLabel ?? vm.label(doc.status ?? ""))
                    }
                    .onAppear {
                        if doc.id == vm.items.last?.id { Task { await vm.loadMore() } }
                    }
                }
            }
            .listRowBackground(Brand.card)
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Brand.bg.ignoresSafeArea())
        .listState(vm.loadState, isEmpty: vm.items.isEmpty, emptyIcon: "tray",
                   emptyTitle: "Документов нет", emptySubtitle: emptySubtitle,
                   retry: { Task { await vm.load() } })
        .navigationTitle("ЭДО (входящие)")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $vm.query, prompt: "Номер, поставщик или ИНН")
        .onChange(of: vm.query) { _ in vm.queryChanged() }
        .toolbar { toolbarContent }
        .refreshable { await vm.load() }
        .task { if vm.loadState == .idle { await vm.load() } }
        .sheet(item: $web) { l in
            SafariView(url: l.url).ignoresSafeArea()
        }
    }

    private var emptySubtitle: String {
        vm.connected ? "Новые УПД от поставщиков появятся здесь сами — раз в минуту."
                     : "Подключите Диадок или загрузите УПД из XML-файла поставщика — в кабинете."
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .navigationBarTrailing) {
            if vm.connected {
                Button { Task { await vm.sync() } } label: {
                    if vm.syncing { ProgressView() } else { Image(systemName: "arrow.clockwise") }
                }
                .disabled(vm.syncing)
                .accessibilityLabel("Обновить")
            }
            Button { openCabinet() } label: { Image(systemName: "safari") }
                .accessibilityLabel("Открыть в кабинете")
                .accessibilityHint(EdoCabinet.hint)
        }
    }

    private func openCabinet() {
        if let u = EdoCabinet.url() { web = PayLink(url: u) }
    }

    @ViewBuilder
    private var bannerSection: some View {
        if let text = bannerText {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text(text).font(.footnote).foregroundColor(Brand.text)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Открыть в кабинете") { openCabinet() }
                        .font(.footnote.weight(.semibold))
                        .buttonStyle(.borderless)
                        .accessibilityHint(EdoCabinet.hint)
                }
            }
            .listRowBackground(Brand.amber.opacity(0.15))
        }
    }

    /// Баннер состояния подключения — тексты кабинета (paintBanner).
    private var bannerText: String? {
        guard let st = vm.state else { return nil }
        if st.op?.configured == false {
            return "Подключение ЭДО ещё не настроено площадкой. Пока доступна загрузка УПД и УКД из XML-файла поставщика — в кабинете."
        }
        guard let a = st.account else { return nil }
        let s = a.status ?? ""
        if s == "error" || s == "revoked" {
            let e = (a.lastError ?? "").isEmpty ? "Войдите заново." : (a.lastError ?? "")
            return "Подключение к Диадоку требует внимания. \(e)"
        }
        if s == "connected" && a.errorCode == "subscription" {
            return "У вашего ящика в Диадоке закончилась подписка на API — входящие не загружаются. Продлите её у Контура."
        }
        return nil
    }

    private var filterChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                FilterChip(title: "Все", selected: vm.status.isEmpty) { vm.setStatus("") }
                ForEach(EdoStatusStyle.order, id: \.self) { code in
                    FilterChip(title: vm.label(code), selected: vm.status == code,
                               badge: vm.counts[code] ?? 0) { vm.setStatus(code) }
                }
            }
            .padding(.horizontal, 16)
        }
    }
}

/// Строка списка входящих.
struct EdoDocRow: View {
    let doc: EdoDoc
    let statusLabel: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(EdoLogic.title(kindLabel: doc.kindLabel, docNo: doc.docNo, docDate: doc.docDate))
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(Brand.text)
                Spacer(minLength: 8)
                Text(Money.rub(doc.totalGross))
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(Brand.text)
            }
            Text(supplierText)
                .font(.footnote)
                .foregroundColor(Brand.muted)
            WrapHStack(spacing: 6, lineSpacing: 4) {
                StatusBadge(text: statusLabel, color: EdoStatusStyle.color(doc.status))
                if doc.unseen == true { StatusBadge(text: "новый", color: .blue) }
                if (doc.receiptDocId ?? 0) > 0 { StatusBadge(text: "приход", color: Brand.green) }
                Text(countsText).font(.caption).foregroundColor(Brand.muted)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    private var supplierText: String {
        let name = (doc.supplierName ?? "").isEmpty ? "Поставщик не указан" : (doc.supplierName ?? "")
        let inn = doc.supplierInn ?? ""
        return inn.isEmpty ? name : "\(name) · ИНН \(inn)"
    }

    private var countsText: String {
        let lines = RuPlural.count(doc.linesCount ?? 0, "позиция", "позиции", "позиций")
        let codes = doc.codesCount ?? 0
        if codes > 0 { return lines + " · " + RuPlural.count(codes, "код", "кода", "кодов") }
        return lines
    }
}
