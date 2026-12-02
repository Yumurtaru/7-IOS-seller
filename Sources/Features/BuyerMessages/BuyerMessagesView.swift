import SwiftUI

// ============================================================================
//  Круг Н (П-103): «Ещё» → «Сообщения покупателей» — список диалогов покупателей
//  с заведением (GET /api/seller/shop-threads). Фильтр «Все / Непрочитанные /
//  Заблокированные», по нажатию — переписка (BuyerChatView). Push shop_message
//  (_aud=seller) открывает раздел и нужную переписку (router.openBuyerThreadId).
// ============================================================================

enum BuyerThreadFilter: String, CaseIterable, Identifiable {
    case all = ""
    case unread = "unread"
    case blocked = "blocked"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "Все"
        case .unread: return "Непрочитанные"
        case .blocked: return "Заблокированные"
        }
    }
}

@MainActor
final class BuyerMessagesListViewModel: ObservableObject {
    @Published private(set) var threads: [ShopChatThread] = []
    @Published private(set) var state: LoadState = .idle
    @Published var filter: BuyerThreadFilter = .all
    @Published private(set) var loadingMore = false
    private var page = 1
    private var pages = 1

    /// Список в стеке экранов (слабая ссылка: пока экран жив — не nil). MoreView по ней
    /// не кладёт второй такой же экран поверх при push.
    static weak var current: BuyerMessagesListViewModel?

    init() {
        Self.current = self
    }

    /// Первая страница. showSpinner — показать загрузку, даже если список уже есть (смена фильтра).
    func reload(showSpinner: Bool) async {
        let f = filter
        if showSpinner || threads.isEmpty { state = .loading }
        do {
            let p = try await API.shared.shopChatThreads(status: f.rawValue, page: 1)
            guard f == filter else { return }
            threads = p.items
            page = p.page
            pages = p.pages
            state = .loaded
            if let u = p.unreadTotal { BuyerMessagesUnreadStore.shared.update(unread: u) }
        } catch is CancellationError {
        } catch {
            if Task.isCancelled || f != filter { return }
            // Тихое обновление не затирает уже показанный список ошибкой.
            if threads.isEmpty || showSpinner { state = .failed(error.localizedDescription) }
        }
    }

    func loadMore() async {
        guard !loadingMore, page < pages else { return }
        loadingMore = true
        defer { loadingMore = false }
        let f = filter
        guard let p = try? await API.shared.shopChatThreads(status: f.rawValue, page: page + 1), f == filter else { return }
        let known = Set(threads.map { $0.id })
        threads += p.items.filter { !known.contains($0.id) }
        page = p.page
        pages = p.pages
    }
}

struct BuyerMessagesView: View {
    @EnvironmentObject var router: DeepLinkRouter
    @StateObject private var vm = BuyerMessagesListViewModel()
    @Environment(\.scenePhase) private var scenePhase
    @State private var pushThreadId = 0
    @State private var showPush = false

    var body: some View {
        VStack(spacing: 0) {
            Picker("Фильтр", selection: $vm.filter) {
                ForEach(BuyerThreadFilter.allCases) { f in
                    Text(f.title).tag(f)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            threadList
        }
        .background(Brand.bg.ignoresSafeArea())
        .navigationTitle("Сообщения покупателей")
        .navigationBarTitleDisplayMode(.inline)
        .task { await vm.reload(showSpinner: false) }
        .onChange(of: vm.filter) { _ in
            Task { await vm.reload(showSpinner: true) }
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active { Task { await vm.reload(showSpinner: false) } }
        }
        // Push при открытом приложении: список перечитывается сразу, без «потянуть вниз».
        .onReceive(NotificationCenter.default.publisher(for: .buyerMessagesPush)) { _ in
            Task { await vm.reload(showSpinner: false) }
        }
        .onReceive(router.$openBuyerThreadId.receive(on: DispatchQueue.main)) { id in
            consumePush(id)
        }
        .navigationDestination(isPresented: $showPush) {
            BuyerChatView(threadId: pushThreadId, titleHint: pushTitle)
        }
    }

    private var pushTitle: String {
        vm.threads.first(where: { $0.id == pushThreadId })?.displayName ?? ""
    }

    private var threadList: some View {
        List {
            ForEach(vm.threads) { t in
                NavigationLink {
                    BuyerChatView(threadId: t.id, titleHint: t.displayName)
                } label: {
                    BuyerThreadRow(thread: t)
                }
                .listRowBackground(Brand.card)
                .onAppear {
                    if t.id == vm.threads.last?.id { Task { await vm.loadMore() } }
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .refreshable { await vm.reload(showSpinner: false) }
        .listState(vm.state, isEmpty: vm.threads.isEmpty,
                   emptyIcon: "bubble.left.and.bubble.right",
                   emptyTitle: emptyTitle,
                   emptySubtitle: emptySubtitle,
                   retry: { Task { await vm.reload(showSpinner: true) } })
    }

    private var emptyTitle: String {
        switch vm.filter {
        case .all: return "Сообщений пока нет"
        case .unread: return "Нет непрочитанных"
        case .blocked: return "Нет заблокированных"
        }
    }

    private var emptySubtitle: String? {
        vm.filter == .all ? "Покупатели смогут написать вам с карточки заведения" : nil
    }

    /// Открыть переписку из push. Уже открытая — только обновить.
    private func consumePush(_ id: Int?) {
        guard let id, id > 0 else { return }
        router.openBuyerThreadId = nil
        if let live = BuyerChatViewModel.liveOnScreen, live.threadId == id {
            live.pollNow()
            return
        }
        pushThreadId = id
        if showPush {
            showPush = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { showPush = true }
        } else {
            showPush = true
        }
    }
}

private struct BuyerThreadRow: View {
    let thread: ShopChatThread

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "person.crop.circle.fill")
                .font(.system(size: 34))
                .foregroundColor(Brand.muted)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(thread.displayName)
                        .font(.subheadline.weight(thread.unread > 0 ? .bold : .semibold))
                        .foregroundColor(Brand.text)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(DateFmt.short(thread.lastMessageAt ?? thread.last?.createdAt))
                        .font(.caption2)
                        .foregroundColor(Brand.muted)
                }
                HStack(spacing: 6) {
                    Text(preview)
                        .font(.footnote)
                        .foregroundColor(Brand.muted)
                        .lineLimit(2)
                    Spacer(minLength: 4)
                    if thread.unread > 0 {
                        StatusBadge(text: "\(thread.unread)", color: Brand.accent)
                    }
                }
                if thread.blockedByMe {
                    Text("Заблокирован")
                        .font(.caption2)
                        .foregroundColor(Brand.red)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private var preview: String {
        guard let last = thread.last else { return "" }
        return last.mine ? "Вы: \(last.text)" : last.text
    }
}
