import SwiftUI
import Combine

// ============================================================================
//  Заказы — GET /api/seller/orders?status=&payment=&date=&page= (по 20 на
//  страницу, has_more от сервера). Фильтры-чипы по статусу и оплате, день
//  оформления (?date=), поиск по номеру/телефону/имени на сервере (?search=,
//  П-61 №1; с задержкой ввода, вместе с фильтрами), deep link в деталь.
// ============================================================================

@MainActor
final class OrdersViewModel: ObservableObject {
    @Published var items: [OrderSummary] = []
    @Published var state: LoadState = .idle
    @Published var statusFilter: String? = "active" {
        didSet { if statusFilter != oldValue { items = []; state = .loading; gen += 1; Task { await reload() } } }
    }
    // Смена фильтра убирает старые строки: если новый запрос не удастся, под
    // чипом «Отменённые» не должны остаться активные заказы.
    @Published var paymentFilter: String? {
        didSet { if paymentFilter != oldValue { items = []; state = .loading; gen += 1; Task { await reload() } } }
    }
    /// День оформления (сервер: ?date=yyyy-MM-dd, routes/seller.php). nil — за всё время.
    @Published var dateFilter: Date? {
        didSet { if dateFilter != oldValue { items = []; state = .loading; gen += 1; Task { await reload() } } }
    }
    /// Набранный поиск (номер, телефон или имя). Запрос уходит на сервер через
    /// 400 мс после последней буквы; прежний запрос отменяется.
    @Published var search = "" {
        didSet { if search != oldValue { scheduleSearch() } }
    }
    /// Поиск, с которым загружен список (?search=); "" — без поиска.
    @Published private(set) var appliedSearch = ""
    /// ВА (сайт А618): порядок списка. «Сначала старые» → ?sort=old; пункт выбора виден,
    /// только если в последнем ответе есть meta.sort (sortAvailable).
    @Published var sort: OrderSort = .new {
        didSet { if sort != oldValue { items = []; state = .loading; gen += 1; Task { await reload() } } }
    }
    @Published private(set) var sortAvailable = false
    private var searchTask: Task<Void, Never>?
    private var page = 1
    @Published private(set) var hasMore = false
    private var loadingMore = false
    /// Следующая страница не загрузилась. Раньше ошибка глоталась, а строка-
    /// триггер уже показана — лента вставала, и заказы ниже были не видны.
    @Published var moreError: String?
    /// Поколение списка: ответ устаревшего фильтра (или дозагрузка старого
    /// списка), пришедший после reload(), не должен перетирать новые данные.
    private var gen = 0

    /// Вычисляем, а не константа: подписи «Готовятся»/«Собираются»/«В работе»
    /// зависят от типа организации, а он известен только после /api/seller/me.
    static var statusChips: [(String?, String)] {
        // Бронь жилья идёт new → accepted → done: шаги доставки ей не нужны.
        if OrderStatuses.shopType == "lodging" {
            return [("active", "Активные"), (nil, "Все"), ("new", "Новые"), ("accepted", "Принятые"),
                    ("done", "Выполнены"), ("cancelled", "Отменённые")]
        }
        return [
            ("active", "Активные"), (nil, "Все"), ("new", "Новые"), ("accepted", "Принятые"),
            ("preparing", OrderStatuses.filterLabel("preparing")),
            ("ready", OrderStatuses.filterLabel("ready")),
            ("in_delivery", "В пути"),
            ("done", "Выполнены"), ("cancelled", "Отменённые"),
        ]
    }

    /// Параметр ?date= для сервера: календарный день, выбранный продавцом.
    var dateParam: String? {
        guard let d = dateFilter else { return nil }
        let c = Calendar.current.dateComponents([.year, .month, .day], from: d)
        guard let y = c.year, let m = c.month, let day = c.day else { return nil }
        return String(format: "%04d-%02d-%02d", y, m, day)
    }

    private var trimmedSearch: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }
    var isSearching: Bool { !appliedSearch.isEmpty }
    private var searchParam: String? { appliedSearch.isEmpty ? nil : appliedSearch }

    /// Поиск на сервере: ждём паузу в наборе, затем первая страница с ?search=.
    /// Отменяется только ожидание паузы; сам запрос идёт отдельной задачей
    /// (ответ устаревшего поиска отсекает gen). Иначе отмена посреди запроса
    /// оставляла пустой список со спиннером: «12» → стёрли «3» → поиск тот же.
    private func scheduleSearch() {
        searchTask?.cancel()
        let term = trimmedSearch
        // Тот же поиск уже на экране — перечитывать нечего; но если его загрузка
        // так и не закончилась (список пуст, спиннер) — перечитываем.
        if term == appliedSearch {
            if state == .loading && items.isEmpty { Task { await reload() } }
            return
        }
        searchTask = Task { [weak self] in
            if !term.isEmpty { try? await Task.sleep(nanoseconds: 400_000_000) }
            guard !Task.isCancelled, let self = self else { return }
            self.appliedSearch = term
            self.items = []
            self.state = .loading
            self.gen += 1
            Task { await self.reload() }
        }
    }

    /// ВА: сверка meta ответа с отправленным (каждая страница — первая, догрузка, перечитывание).
    /// false — ответ не годится: просили «Сначала старые», а сервер откатили; выбор уже сброшен
    /// на «Сначала новые» (didSet перечитает список), вызывающий выходит.
    /// Поиск заказов на сервере есть с А116, а meta — только с А618: без meta.search поиск
    /// всё равно работает, поэтому отсутствие ключа здесь не трогаем.
    private func acceptMeta(_ meta: [String: Any], sentSort: OrderSort) -> Bool {
        sortAvailable = Ba.sortAvailable(meta)
        if Ba.sortRolledBack(sent: sentSort, meta: meta) {
            sortAvailable = false
            sort = .new
            return false
        }
        return true
    }

    /// Сколько строк пришло первой страницей — чтобы при мягком обновлении
    /// заменить именно её, а догруженные страницы оставить.
    private var firstPageCount = 0
    private var keepReloadRunning = false
    private var reloadPending = false
    /// Сколько страниц перечитывать за раз: дальше — хвост как был (лимит запросов хостинга).
    private static let maxRefreshPages = 5

    /// keepPages: обновить первую страницу, не выбрасывая догруженные.
    /// Раньше возврат из заказа (.task срабатывает снова) и смена статуса
    /// откатывали список к 20 строкам — прокрутка прыгала.
    func reload(keepPages: Bool = false) async {
        // Мягкое перечитывание уже идёт — повторный вызов (push + возврат из фона + новый заказ
        // приходят подряд) не плодит новые серии запросов; как на Android.
        // Пропущенный вызов не теряется: после прохода перечитаем ещё раз.
        if keepPages && keepReloadRunning { reloadPending = true; return }
        if keepPages { keepReloadRunning = true }
        defer {
            if keepPages {
                keepReloadRunning = false
                if reloadPending {
                    reloadPending = false
                    Task { await self.reload(keepPages: true) }
                }
            }
        }
        gen += 1
        let myGen = gen
        moreError = nil
        if items.isEmpty { state = .loading }
        let sentSort = sort
        let sentSearch = searchParam
        do {
            let (res, meta) = try await API.shared.ordersPage(status: statusFilter, payment: paymentFilter, date: dateParam,
                                                              search: sentSearch, sort: sentSort, page: 1)
            guard myGen == gen else { return }
            guard acceptMeta(meta, sentSort: sentSort) else { return }
            if keepPages && page > 1 {
                // Перечитываем ВСЕ загруженные страницы: склейка «новая первая +
                // старый хвост» теряла строки на стыке, когда приходили новые
                // заказы, и держала устаревшие статусы ниже первой страницы.
                var all = res.items
                var more = res.hasMore ?? false
                var p = 1
                let upTo = min(page, Self.maxRefreshPages)
                while p < upTo, more {
                    p += 1
                    let (r, rMeta) = try await API.shared.ordersPage(status: statusFilter, payment: paymentFilter, date: dateParam,
                                                                     search: sentSearch, sort: sentSort, page: p)
                    guard myGen == gen else { return }
                    guard acceptMeta(rMeta, sentSort: sentSort) else { return }
                    all += r.items
                    more = r.hasMore ?? false
                }
                // Долистано дальше 5 страниц: перечитаны первые, хвост оставляем как был.
                if page > upTo && more {
                    let fresh = Set(all.map(\.orderId))
                    let lastKnown = items.lastIndex(where: { fresh.contains($0.orderId) })
                    let tail = lastKnown.map { Array(items.suffix(from: $0 + 1)) } ?? Array(items.dropFirst(all.count))
                    all += tail
                } else {
                    page = p
                    hasMore = more
                }
                var seen = Set<Int>()
                items = all.filter { seen.insert($0.orderId).inserted }
            } else {
                page = 1
                items = res.items
                hasMore = res.hasMore ?? false
            }
            firstPageCount = res.items.count
            state = .loaded
            // Под фильтром «за день» (например, вчера) новых заказов на экране нет —
            // звонок нового заказа не гасим.
            // Под поиском — тоже: в выдаче поиска нового заказа может не быть.
            // «Сначала старые» — тоже: новый заказ окажется в конце списка, не на виду.
            if dateFilter == nil && appliedSearch.isEmpty && sentSort == .new { NewOrderPoller.shared.acknowledge() }
        } catch is CancellationError {
            if myGen == gen && state == .loading { state = .idle }   // отмена: спиннер не должен висеть
        } catch {
            guard myGen == gen else { return }
            state = .failed(error.localizedDescription)
        }
    }

    func loadMoreIfNeeded(current: OrderSummary) async {
        guard hasMore, !loadingMore, current.orderId == items.last?.orderId else { return }
        loadingMore = true
        defer { loadingMore = false }
        let myGen = gen
        moreError = nil
        let sentSort = sort
        let sentSearch = searchParam
        do {
            let (res, meta) = try await API.shared.ordersPage(status: statusFilter, payment: paymentFilter, date: dateParam,
                                                              search: sentSearch, sort: sentSort, page: page + 1)
            guard myGen == gen else { return }
            guard acceptMeta(meta, sentSort: sentSort) else { return }
            page += 1
            // Смещение страниц «плывёт», когда появляются новые записи: одна и та же
            // запись может прийти дважды, а дубли id ломают ForEach.
            let known = Set(items.map(\.orderId))
            items += res.items.filter { !known.contains($0.orderId) }
            hasMore = res.hasMore ?? false
        } catch is CancellationError {
        } catch {
            guard myGen == gen else { return }
            moreError = error.localizedDescription
        }
    }

    /// «Повторить» под лентой: та же догрузка с последней строки.
    func retryMore() async {
        guard let last = items.last else { return }
        await loadMoreIfNeeded(current: last)
    }
}

struct OrdersView: View {
    @EnvironmentObject var router: DeepLinkRouter
    @EnvironmentObject var session: Session
    @EnvironmentObject var poller: NewOrderPoller
    @StateObject private var vm = OrdersViewModel()
    @State private var pushedOrderId: Int?
    /// Деталь реально на экране — новый заказ меняем на месте (.id), без
    /// закрытия и повторного открытия.
    @State private var detailShown = false
    @State private var pushedChat = false
    /// Повторный push «чат» по заказу, деталь которого уже открыта из push:
    /// id тот же, экран не пересоздавался — и чат не открывался. Счётчик в .id.
    @State private var chatNonce = 0
    @State private var showDatePicker = false
    /// «Не гасить экран на вкладке «Заказы»» (Ещё → Уведомления) — телефон/планшет на стойке.
    @AppStorage(OrderAlertPrefs.keepScreenOnKey) private var keepScreenOn = false
    @State private var tabVisible = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // Опрос новых заказов не проходит — заказы перестали приходить.
                OrdersConnectionBanner(poller: poller)
                chips
                paymentChips
                List {
                    ForEach(vm.items) { order in
                        NavigationLink {
                            OrderDetailView(orderId: order.orderId, onChanged: { Task { await vm.reload(keepPages: true) } })
                        } label: {
                            OrderRow(order: order)
                        }
                        .listRowBackground(Brand.card)
                        .task { await vm.loadMoreIfNeeded(current: order) }
                    }
                    if let err = vm.moreError, !vm.items.isEmpty {
                        Button { Task { await vm.retryMore() } } label: {
                            Text("Не загрузилось: \(err) · Повторить")
                                .font(.footnote.weight(.semibold))
                                .foregroundColor(Brand.red)
                                .frame(maxWidth: .infinity)
                        }
                        .listRowBackground(Brand.card)
                    }
                }
                .listStyle(.insetGrouped)
                .scrollContentBackground(.hidden)
                .refreshable { await vm.reload() }
                .listState(vm.state, isEmpty: vm.items.isEmpty,
                           emptyIcon: vm.isSearching ? "magnifyingglass" : "bag", emptyTitle: emptyTitle,
                           emptySubtitle: emptySubtitle,
                           retry: { Task { await vm.reload() } },
                           // 68-SI-1: пустой результат под фильтром/поиском — выход одним нажатием.
                           emptyActionTitle: hasNarrowing ? "Сбросить фильтры" : nil,
                           emptyAction: hasNarrowing ? { resetFilters() } : nil)
            }
            .background(Brand.bg.ignoresSafeArea())
            .navigationTitle("Заказы")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $vm.search, prompt: Ba.searchPlaceholder)
            .toolbar {
                ToolbarItem(placement: .principal) { ShopSwitcherMenu() }
                // ВА: порядок списка — только когда сервер его знает (в ответе есть meta.sort).
                ToolbarItem(placement: .navigationBarTrailing) {
                    if vm.sortAvailable {
                        Menu {
                            Picker("Порядок", selection: $vm.sort) {
                                ForEach(OrderSort.allCases) { o in Text(o.title).tag(o) }
                            }
                        } label: {
                            Image(systemName: "arrow.up.arrow.down")
                        }
                        .accessibilityLabel("Порядок заказов")
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { showDatePicker = true } label: {
                        Image(systemName: vm.dateFilter == nil ? "calendar" : "calendar.badge.clock")
                    }
                    .accessibilityLabel("Заказы за день")
                }
            }
            .sheet(isPresented: $showDatePicker) {
                OrdersDaySheet(selected: vm.dateFilter) { vm.dateFilter = $0 }
            }
            // Возврат из заказа снова запускает .task — догруженные страницы не теряем.
            .task { await vm.reload(keepPages: true) }
            // Поллер нашёл новый заказ — открытый список обновляем сам: раньше
            // звенело, а заказа на экране не было до «потянуть вниз».
            .onChange(of: poller.newCount) { n in
                if n > 0 { Task { await vm.reload(keepPages: true) } }
            }
            // Push «новый заказ» на открытом экране: число новых могло остаться
            // прежним (предыдущий приняли на кассе), и заказа в ленте не было.
            .onChange(of: poller.pushArrivals) { _ in
                Task { await vm.reload(keepPages: true) }
            }
            // Возврат в приложение: за время в фоне заказы могли отменить, принять
            // с другого телефона или выдать. Счётчик новых при этом не менялся, и
            // в ленте до «потянуть вниз» висели старые статусы.
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
                Task { await vm.reload(keepPages: true) }
            }
            // Клиент отменил, курьер вернул, отмена в кассе (push на открытом
            // приложении) — заказ не должен висеть в «Активных» до «потянуть вниз».
            .onReceive(NotificationCenter.default.publisher(for: .orderChangedPush)) { _ in
                Task { await vm.reload(keepPages: true) }
            }
            // Связь вернулась — лента могла устареть за время без сети.
            .onChange(of: poller.connectionLost) { lost in
                if !lost { Task { await vm.reload(keepPages: true) } }
            }
            // iOS 16-совместимый пуш детали по deep link (navigationDestination(item:) — только iOS 17)
            .navigationDestination(isPresented: Binding(
                get: { pushedOrderId != nil },
                set: { if !$0 { pushedOrderId = nil } }
            )) {
                if let id = pushedOrderId {
                    // id: второй push при открытой детали показывал прежний заказ.
                    OrderDetailView(orderId: id, openChat: pushedChat,
                                    onChanged: { Task { await vm.reload(keepPages: true) } })
                        .id("\(id)#\(chatNonce)")
                        .onAppear { detailShown = true }
                        .onDisappear { detailShown = false }
                }
            }
            .onReceive(router.$openOrderId.receive(on: DispatchQueue.main)) { id in
                guard let id = id else { return }
                // Флаг чата забираем сразу: иначе следующий переход к этому
                // заказу сам открывал чат.
                pushedChat = router.openChatForOrderId == id
                if pushedChat && detailShown && pushedOrderId == id { chatNonce += 1 }
                router.openOrderId = nil
                router.openChatForOrderId = nil
                openPushed(id)
            }
        }
        // Экран не гаснет, только пока открыта вкладка «Заказы» и включён тумблер.
        .onAppear { tabVisible = true; UIApplication.shared.isIdleTimerDisabled = keepScreenOn }
        .onDisappear { tabVisible = false; UIApplication.shared.isIdleTimerDisabled = false }
        // Тумблер переключают в «Ещё» — вкладка «Заказы» в это время не видна.
        .onChange(of: keepScreenOn) { on in if tabVisible { UIApplication.shared.isIdleTimerDisabled = on } }
    }

    /// Под чипом «Активные» (он выбран по умолчанию) пустой экран писал
    /// «Заказов нет», хотя выполненные заказы есть — называем фильтр.
    private var emptyTitle: String {
        if vm.isSearching { return "По запросу «\(vm.appliedSearch)» заказов не найдено" }
        if vm.dateFilter != nil { return "За этот день заказов нет" + (vm.statusFilter == nil && vm.paymentFilter == nil ? "" : " с таким фильтром") }
        if vm.statusFilter == nil && vm.paymentFilter == nil { return "Заказов пока нет" }
        if vm.statusFilter == "active" && vm.paymentFilter == nil { return "Активных заказов нет" }
        return "Нет заказов с таким фильтром"
    }

    /// Что-то сужает список: поиск, день, оплата или статус не «Активные».
    private var hasNarrowing: Bool {
        vm.isSearching || vm.dateFilter != nil || vm.paymentFilter != nil
            || (vm.statusFilter != nil && vm.statusFilter != "active")
    }

    /// Возврат к виду по умолчанию («Активные», без поиска, дня и оплаты).
    private func resetFilters() {
        vm.search = ""
        vm.dateFilter = nil
        vm.paymentFilter = nil
        vm.statusFilter = "active"
    }

    /// Новая организация (draft/review) клиентам не видна, и обещание «заказы
    /// появятся со звуковым сигналом» вводило в заблуждение — объясняем почему.
    private var emptySubtitle: String {
        if vm.isSearching {
            return vm.statusFilter == nil && vm.paymentFilter == nil && vm.dateFilter == nil
                ? "Проверьте номер, телефон или имя."
                : "Поиск учитывает фильтры сверху — выберите «Все», чтобы искать среди всех заказов."
        }
        if vm.dateFilter != nil || (vm.statusFilter != nil && vm.statusFilter != "active") || vm.paymentFilter != nil {
            return "Измените фильтры, чтобы увидеть другие заказы."
        }
        switch session.shopStatus {
        case "draft": return "Организация ещё не опубликована — клиенты её не видят. Заполните чек-лист на Сводке и отправьте на проверку."
        case "review": return "Организация на проверке. Заказы начнут приходить после публикации."
        case "paused": return "Магазин на паузе — новые заказы не принимаются. Включить приём можно в разделе «Ещё»."
        default: return "Новые заказы появятся здесь со звуковым сигналом"
        }
    }

    /// Повторный тап по вкладке «Заказы» снимает деталь со стека, но сеттер
    /// Binding не вызывается: pushedOrderId оставался «висеть», и следующий push
    /// (или тот же заказ) ничего не открывал. Сначала сбрасываем, потом идём.
    private func openPushed(_ id: Int) {
        if pushedOrderId == nil || detailShown { pushedOrderId = id; return }
        pushedOrderId = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { pushedOrderId = id }
    }

    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(OrdersViewModel.statusChips, id: \.1) { value, title in
                    FilterChip(title: title, selected: vm.statusFilter == value) {
                        vm.statusFilter = value
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
    }

    /// Паритет с Android: оплата — вторым рядом чипов на виду (раньше — иконка
    /// в шапке, и включённый фильтр было не заметить). Первый чип — день.
    private var paymentChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if let d = vm.dateFilter {
                    FilterChip(title: "📅 " + Self.dayTitle(d) + "  ✕", selected: true) { vm.dateFilter = nil }
                } else {
                    FilterChip(title: "📅 Любой день", selected: false) { showDatePicker = true }
                }
                ForEach(paymentChipValues, id: \.self) { value in
                    FilterChip(title: value.map { $0 == "card_courier" ? "Карта" : PaymentLabels.type($0) } ?? "Любая оплата",
                               selected: vm.paymentFilter == value) {
                        vm.paymentFilter = value
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
        }
    }

    /// «Картой онлайн» — только если такие заказы есть в ленте (или фильтр уже выбран):
    /// онлайн-оплата заказов на сервере выключена, и под чипом всегда было пусто.
    private var paymentChipValues: [String?] {
        let base: [String?] = [nil, "cash", "card_courier", "sbp"]
        let online = vm.paymentFilter == "online_card" || vm.items.contains { $0.paymentType == "online_card" }
        return online ? base + ["online_card"] : base
    }

    static func dayTitle(_ d: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(d) { return "Сегодня" }
        if cal.isDateInYesterday(d) { return "Вчера" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "ru_RU")
        f.dateFormat = cal.component(.year, from: d) == cal.component(.year, from: Date()) ? "d MMM" : "d MMM yyyy"
        return f.string(from: d)
    }
}

/// Красная полоса «Нет связи»: опрос новых заказов дважды подряд не прошёл или
/// iOS сообщает, что сети нет. Нажатие — проверить сейчас.
struct OrdersConnectionBanner: View {
    @ObservedObject var poller: NewOrderPoller

    private static let hm: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm"
        return f
    }()

    var body: some View {
        if poller.connectionLost {
            Button {
                Task { await poller.tick() }
            } label: {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "wifi.slash")
                        .font(.headline)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Нет связи с сервером — новые заказы могут не прийти")
                            .font(.subheadline.weight(.bold))
                            .fixedSize(horizontal: false, vertical: true)
                        Text(subtitle)
                            .font(.caption)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                .foregroundColor(.white)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Brand.red)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityHint("Нажмите, чтобы проверить связь")
        }
    }

    private var subtitle: String {
        guard let at = poller.lastOkAt else { return "Нажмите, чтобы проверить связь" }
        return "Последнее обновление в \(Self.hm.string(from: at)). Нажмите, чтобы проверить"
    }
}

/// «Ждёт 7 мин» у нового заказа; обновляется раз в минуту.
struct OrderWaitLabel: View {
    let since: Date

    var body: some View {
        TimelineView(.everyMinute) { ctx in
            let mins = max(0, Int(ctx.date.timeIntervalSince(since) / 60))
            let color: Color = mins >= 10 ? Brand.red : (mins >= 5 ? Brand.amber : Brand.muted)
            Label(Self.text(mins), systemImage: "hourglass")
                .font(.caption.weight(mins >= 5 ? .bold : .regular))
                .foregroundColor(color)
                .padding(.horizontal, mins >= 5 ? 8 : 0)
                .padding(.vertical, mins >= 5 ? 3 : 0)
                .background(mins >= 5 ? color.opacity(0.15) : Color.clear)
                .clipShape(Capsule())
                .accessibilityLabel("Заказ ждёт принятия \(Self.text(mins))")
        }
    }

    static func text(_ mins: Int) -> String {
        if mins < 1 { return "Ждёт меньше минуты" }
        if mins < 60 { return "Ждёт \(mins) мин" }
        let h = mins / 60
        let m = mins % 60
        return m == 0 ? "Ждёт \(h) ч" : "Ждёт \(h) ч \(m) мин"
    }
}

/// «Ещё → Уведомления»: повторный сигнал по непринятым и «не гасить экран».
struct OrderAlertSettingsRows: View {
    @AppStorage private var repeatRing: Bool
    @AppStorage(OrderAlertPrefs.keepScreenOnKey) private var keepScreenOn = false

    /// Круг Г: значение по умолчанию зависит от типа точки (у жилья — выкл.), как на Android.
    init() {
        _repeatRing = AppStorage(wrappedValue: OrderAlertPrefs.defaultRepeatRing, OrderAlertPrefs.repeatRingKey)
    }

    var body: some View {
        Toggle(isOn: $repeatRing) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Повторять сигнал, пока заказ не принят")
                Text("Раз в минуту, пока приложение открыто")
                    .font(.caption).foregroundColor(Brand.muted)
            }
        }
        .tint(Brand.green)
        Toggle(isOn: $keepScreenOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Не гасить экран на «Заказах»")
                Text("Для телефона или планшета на стойке: экран не гаснет, пока открыта вкладка «Заказы»")
                    .font(.caption).foregroundColor(Brand.muted)
            }
        }
        .tint(Brand.green)
    }
}

/// Выбор дня оформления заказов (фильтр сервера ?date=).
struct OrdersDaySheet: View {
    let selected: Date?
    let onPick: (Date?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var day: Date

    init(selected: Date?, onPick: @escaping (Date?) -> Void) {
        self.selected = selected
        self.onPick = onPick
        _day = State(initialValue: selected ?? Date())
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    DatePicker("День", selection: $day, in: ...Date(), displayedComponents: .date)
                        .environment(\.locale, Locale(identifier: "ru_RU"))
                    Button("Сегодня") { onPick(Calendar.current.startOfDay(for: Date())); dismiss() }
                    Button("Вчера") {
                        let y = Calendar.current.date(byAdding: .day, value: -1, to: Date()) ?? Date()
                        onPick(Calendar.current.startOfDay(for: y)); dismiss()
                    }
                } footer: {
                    Text("Покажем заказы, оформленные в этот день. Остальные фильтры остаются.")
                }
                .listRowBackground(Brand.card)
            }
            .scrollContentBackground(.hidden)
            .background(Brand.bg.ignoresSafeArea())
            .navigationTitle("Заказы за день")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if selected != nil {
                        Button("За всё время") { onPick(nil); dismiss() }
                    } else {
                        Button("Отмена") { dismiss() }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button { onPick(day); dismiss() } label: { Text("Показать").bold() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

struct OrderRow: View {
    let order: OrderSummary

    private var orderNumberText: some View {
        Text("№\(order.dailyNumber ?? order.orderId)")
            .font(.title3.weight(.bold))
            .foregroundColor(Brand.text)
            .lineLimit(1)
    }

    // П-26.7: status_title сервера («Выполнен» у самовывоза вместо
    // «Доставлен» и т.п.); нет его — прежний словарь приложения.
    private var orderStatusBadge: some View {
        StatusBadge(text: order.statusText,
                    color: OrderStatuses.color(order.status))
            .lineLimit(1)
    }

    private var orderTotalText: some View {
        Text(Money.rub(order.total))
            .font(.headline)
            .foregroundColor(Brand.text)
            .lineLimit(1)
            .fixedSize()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // Крупный шрифт: в одну строку не помещается — статус уходит под номер,
            // сумма не переносится («1 250» / «₽»).
            ViewThatFits(in: .horizontal) {
                HStack {
                    orderNumberText
                    orderStatusBadge
                    Spacer()
                    orderTotalText
                }
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        orderNumberText
                        Spacer()
                        orderTotalText
                    }
                    orderStatusBadge
                }
            }
            HStack(spacing: 8) {
                Label(PaymentLabels.delivery(order.deliveryType),
                      systemImage: order.deliveryType == "delivery" ? "bicycle" : "bag")
                Label(PaymentLabels.type(order.paymentType, delivery: order.deliveryType), systemImage: "creditcard")
                if order.paymentStatus == "paid" {
                    StatusBadge(text: "Оплачен", color: Brand.green)
                }
                // Круг И: непрочитанные сообщения покупателя в чате заказа.
                if let unread = order.chatUnread, unread > 0 {
                    Label(String(unread), systemImage: "bubble.left.fill")
                        .foregroundColor(Brand.red)
                        .accessibilityLabel("Новых сообщений: \(unread)")
                }
                // паритет с Android: возврат и «Наличные у курьера» видны прямо в ленте,
                // а не только в карточке заказа.
                if order.paymentStatus == "refunded" || order.paymentStatus == "awaiting_courier_cash" {
                    StatusBadge(text: PaymentLabels.status(order.paymentStatus), color: Brand.amber)
                }
            }
            .font(.caption)
            .foregroundColor(Brand.muted)
            // Сколько новый заказ ждёт принятия: жёлтый после 5 мин, красный после 10.
            // У предзаказа ориентир — «Ко времени» ниже, не время оформления.
            if order.status == "new", (order.preorderAt ?? "").isEmpty, let created = DateFmt.parse(order.createdAt) {
                OrderWaitLabel(since: created)
            }
            // Предзаказ видно в ленте: время «к которому» важнее времени оформления.
            // Крупнее и с плашкой: мелкую строку легко пропустить, а от этого
            // времени зависит, когда начинать готовить.
            if let pre = order.preorderAt, !pre.isEmpty {
                Label("Ко времени: " + DateFmt.wall(pre), systemImage: "clock.fill")
                    .font(.subheadline.weight(.bold))
                    .foregroundColor(Brand.amber)
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Brand.amber.opacity(0.15))
                    .clipShape(Capsule())
            }
            // «Найти в городе»: бронь товара — время и код (если список их отдаёт).
            if let rsv = order.reserveLabel {
                Label(rsv, systemImage: "lock.fill")
                    .font(.caption.weight(.bold))
                    .foregroundColor(Brand.accent)
                    .lineLimit(1)
            }
            // Бронь жилья видно сразу в списке: даты важнее способа получения,
            // которого у проживания нет.
            if let lg = order.lodging {
                Text("Бронь · " + lg.datesText + " · " + lg.statusText)
                    .font(.caption.weight(.semibold))
                    .foregroundColor(Brand.accent)
                    .lineLimit(1)
            }
            // паритет с Android: комментарий клиента к записи (client_comment) — мастер
            // видит его сразу в ленте.
            if let cc = order.clientComment?.trimmingCharacters(in: .whitespacesAndNewlines), !cc.isEmpty {
                Text("💬 " + cc)
                    .font(.caption)
                    .foregroundColor(Brand.text)
                    .lineLimit(2)
            }
            HStack {
                // паритет с Android: имя и телефон клиента одной строкой.
                let who = joinedNonEmpty([order.client, order.clientPhone], separator: " · ")
                if !who.isEmpty {
                    Text(who).font(.caption).foregroundColor(Brand.muted).lineLimit(1)
                }
                Spacer()
                Text(DateFmt.short(order.createdAt))
                    .font(.caption)
                    .foregroundColor(Brand.muted)
            }
        }
        .padding(.vertical, 4)
    }
}
