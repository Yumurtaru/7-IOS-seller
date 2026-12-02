import SwiftUI
import Combine

// ============================================================================
//  Деталь заказа — GET /api/seller/orders/{id}.
//  Смена статуса только по допустимым переходам (машина статусов — зеркало
//  $allowed из routes/seller.php, сервер валидирует), отмена с причиной,
//  позиции с модификаторами, телефон клиента (tel:), лог статусов, чат.
// ============================================================================

extension Notification.Name {
    /// Push по заказу, изменённому не в этом приложении (order_cancelled, order_returned,
    /// pos_cancel), на открытом приложении; userInfo["order_id"]. Шлёт AppDelegate.willPresent.
    static let orderChangedPush = Notification.Name("yumurta.orderChangedPush")
}

@MainActor
final class OrderDetailViewModel: ObservableObject {
    @Published var order: OrderDetail?
    @Published var state: LoadState = .idle
    @Published var actionError: String?
    @Published var actionNotice: String?
    @Published var isActing = false
    /// Что именно отправляется (код статуса, "course", "edit", "sub", "cancel"):
    /// на нажатой кнопке крутилка, а не просто серые кнопки до 50 с на плохой сети.
    @Published var actingKey: String?

    let orderId: Int
    init(orderId: Int) { self.orderId = orderId }

    /// Номер последнего чтения: «потянуть вниз» во время смены статуса — и
    /// поздний ответ старого чтения возвращал на экран прежний статус и кнопки.
    private var loadGen = 0

    func load() async {
        loadGen += 1
        let myGen = loadGen
        if order == nil { state = .loading }
        do {
            let fresh = try await API.shared.order(id: orderId)
            guard myGen == loadGen else { return }
            order = fresh
            state = .loaded
        } catch is CancellationError {
            if myGen == loadGen && state == .loading { state = .idle }   // отмена: спиннер не должен висеть
        } catch {
            guard myGen == loadGen else { return }
            state = .failed(error.localizedDescription)
        }
    }

    /// А78: тихое перечитывание для опроса блока «Курьер Yumurta». Заказ уже на
    /// экране — мигнувшая сеть не показывает красную полосу «Не обновилось»
    /// (ошибку просто пропускаем, следующий опрос через 15 с).
    func reloadSilently() async {
        guard order != nil else { await load(); return }
        loadGen += 1
        let myGen = loadGen
        guard let fresh = try? await API.shared.order(id: orderId), myGen == loadGen else { return }
        order = fresh
        state = .loaded
    }

    func setStatus(_ status: String, prepMinutes: Int? = nil) async -> Bool {
        // Двойной тап по кнопке статуса уходил двумя запросами: второй получал
        // «Недопустимый переход» и показывал ошибку при успешной смене.
        guard !isActing else { return false }
        isActing = true
        actingKey = status
        actionError = nil
        defer { isActing = false; actingKey = nil; DashboardViewModel.markOrdersChanged() }
        do {
            _ = try await API.shared.setOrderStatus(id: orderId, status: status, prepMinutes: prepMinutes)
            await load()
            // Принятый заказ уходит из «новых» сразу, а не через 30 с опроса:
            // иначе следующий заказ в эти 30 с не менял счётчик (было 1 — стало 1)
            // и приходил без звонка.
            if status == "accepted" { await NewOrderPoller.shared.tick() }
            return true
        } catch {
            let text = error.localizedDescription   // «Недопустимый переход статуса» и т.п.
            await load()   // статус мог уже смениться — показываем актуальный
            // Круг Г: ответ на прошлое нажатие потерялся, заказ уже в нужном статусе —
            // повтор получил 422/409, но действие выполнено: без красной ошибки.
            if order?.status == status {
                actionError = nil
                actionNotice = "Готово"
                if status == "accepted" { await NewOrderPoller.shared.tick() }
                return true
            }
            actionError = text
            return false
        }
    }

    /// К-65: «Подать курс N». Пока идёт запрос - isActing блокирует повторное
    /// нажатие; после ответа (в т.ч. already:true) заказ перечитываем.
    func serveCourse(_ course: Int) async -> Bool {
        guard !isActing else { return false }
        isActing = true
        actingKey = "course"
        actionError = nil
        defer { isActing = false; actingKey = nil }
        do {
            _ = try await API.shared.serveCourse(id: orderId, course: course)
            DashboardViewModel.markOrdersChanged()
            await load()
            return true
        } catch is CancellationError {
            return false
        } catch {
            actionError = error.localizedDescription   // текст сервера (409/422/403)
            await load()
            return false
        }
    }

    /// Правка состава: шлём только изменённые строки, суммы пересчитывает сервер.
    /// Любая ошибка (в том числе 409 «заказ уже изменили») заканчивается
    /// перечитыванием заказа — на экране всегда актуальные данные.
    func editItems(rev: Int, reason: String, lines: [(id: Int, qty: Decimal)]) async -> Bool {
        guard !lines.isEmpty, !isActing else { return false }
        isActing = true
        actingKey = "edit"
        actionError = nil
        defer { isActing = false; actingKey = nil }
        actionNotice = nil
        do {
            let res = try await API.shared.editOrderItems(id: orderId, rev: rev,
                                                          reason: reason.isEmpty ? nil : reason, lines: lines)
            DashboardViewModel.markOrdersChanged()   // сумма и выручка «Сегодня» изменились
            // Сервер предупреждает: заказ уже оплачен и сумма уменьшилась —
            // разницу клиенту нужно вернуть отдельно (сама она не вернётся).
            if res.paidWarning == true {
                actionNotice = Self.paidEditNotice(before: res.change?.totalBefore, after: res.change?.totalAfter)
            }
            await load()
            return true
        } catch {
            actionError = error.localizedDescription
            await load()
            return false
        }
    }

    /// П-72 п.4: предложить замену. 409 — клиент уже ответил; любая ошибка кончается
    /// перечитыванием заказа. 422 (foreign_product, товар недоступен, заказ уже собран) — текст сервера.
    func proposeSubstitute(itemId: Int, productId: Int, qty: Decimal?) async -> Bool {
        guard !isActing else { return false }
        isActing = true
        actingKey = "sub"
        actionError = nil
        defer { isActing = false; actingKey = nil }
        do {
            try await API.shared.proposeSubstitute(orderId: orderId, itemId: itemId, productId: productId, qty: qty)
            await load()
            return true
        } catch {
            if let e = error as? APIDetailedError, e.status == 409 {
                actionError = "Клиент уже ответил — данные обновлены"
            } else {
                actionError = error.localizedDescription
            }
            await load()
            return false
        }
    }

    func revokeSubstitute(itemId: Int) async {
        guard !isActing else { return }
        isActing = true
        actingKey = "sub"
        actionError = nil
        defer { isActing = false; actingKey = nil }
        do {
            try await API.shared.revokeSubstitute(orderId: orderId, itemId: itemId)
        } catch {
            actionError = error.localizedDescription
        }
        await load()
    }

    /// Круг Г: текст после правки оплаченного заказа (общий с Android, kG_seller_texts.md п.3).
    static func paidEditNotice(before: Decimal?, after: Decimal?) -> String {
        if let b = before, let a = after, b > a {
            return "Заказ уже оплачен: разницу \(Money.rub(b - a)) верните покупателю отдельно — на кассе или в кабинете ЮKassa."
        }
        return "Заказ уже оплачен: разницу верните покупателю отдельно — на кассе или в кабинете ЮKassa."
    }

    /// Круг И: причины отмены с сервера. nil — не загружены / сервер их не знает (прежний ввод причины).
    /// Кэш на сессию приложения: причины грузятся при открытии карточки, лист отмены сразу готов.
    private static var sessionReasons: [CancelReasonItem]?
    @Published var cancelReasons: [CancelReasonItem]? = OrderDetailViewModel.sessionReasons
    private var reasonsAsked = false

    func loadCancelReasons() async {
        guard cancelReasons == nil, !reasonsAsked else { return }
        reasonsAsked = true
        let list = await API.shared.cancelReasons()
        if let list, !list.isEmpty {
            OrderDetailViewModel.sessionReasons = list
            cancelReasons = list
        } else {
            reasonsAsked = false
        }
    }

    /// Круг И: отмена с причиной из списка. refund_due в ответе — сообщение про заявку на возврат.
    func cancel(reasonCode: String, note: String?, cashRefused: Bool = false) async -> Bool {
        guard !isActing else { return false }
        isActing = true
        actingKey = "cancel"
        actionError = nil
        actionNotice = nil
        defer { isActing = false; actingKey = nil; DashboardViewModel.markOrdersChanged() }
        do {
            let ack = try await API.shared.cancelOrder(id: orderId, reasonCode: reasonCode, note: note, cashRefused: cashRefused)
            await load()
            if let text = ack.refundNotice { actionNotice = text }
            await NewOrderPoller.shared.tick()
            return true
        } catch {
            actionError = error.localizedDescription
            await load()
            return false
        }
    }

    func cancel(reason: String, cashRefused: Bool = false) async -> Bool {
        guard !isActing else { return false }
        isActing = true
        actingKey = "cancel"
        actionError = nil
        defer { isActing = false; actingKey = nil; DashboardViewModel.markOrdersChanged() }
        do {
            _ = try await API.shared.cancelOrder(id: orderId, reason: reason, cashRefused: cashRefused)
            await load()
            await NewOrderPoller.shared.tick()   // отменённый новый — тоже не «новый» (см. setStatus)
            return true
        } catch {
            actionError = error.localizedDescription
            await load()
            return false
        }
    }
}

struct OrderDetailView: View {
    @StateObject private var vm: OrderDetailViewModel
    /// Наличные у курьера не получены (отказ у двери / не довёз): можно отменить с отметкой.
    private var cashRefusable: Bool {
        guard let o = vm.order else { return false }
        return o.courierCashStatus == "awaiting" && (o.courierCashTaken ?? 0) <= 0
    }
    @State private var showCancelDialog = false
    @State private var showEditSheet = false
    /// П-94.19: статус («accepted»/«preparing»), по которому открыт выбор «Будет готов через…».
    @State private var prepPickStatus: String?
    @State private var cancelReason = ""
    /// Круг И: выбранная причина из списка сервера (code). nil — не выбрана / списка нет.
    @State private var cancelCode: String?
    @State private var showChat: Bool
    /// Печать недоступна (нет AirPrint) — текст для алерта.
    @State private var printError: String?
    /// А78: опрос блока «Курьер Yumurta» — только пока приложение на экране.
    @Environment(\.scenePhase) private var scenePhase
    var onChanged: (() -> Void)?

    init(orderId: Int, openChat: Bool = false, onChanged: (() -> Void)? = nil) {
        _vm = StateObject(wrappedValue: OrderDetailViewModel(orderId: orderId))
        _showChat = State(initialValue: openChat)
        self.onChanged = onChanged
    }

    var body: some View {
        ScrollView {
            if let o = vm.order {
                VStack(spacing: 14) {
                    headerCard(o)
                    if let err = vm.actionError {
                        Text(err)
                            .font(.footnote)
                            .foregroundColor(Brand.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 4)
                    }
                    if let note = vm.actionNotice {
                        Text(note)
                            .font(.footnote.weight(.semibold))
                            .foregroundColor(Brand.accent)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 4)
                    }
                    actionsCard(o)
                    // А78 «Курьеры Yumurta»: вызов курьера площадки и его статус.
                    PoolOrderBlock(orderId: o.id ?? vm.orderId, call: o.poolCall?.call,
                                   available: o.poolCallAvailable == true) {
                        Task { await vm.load(); onChanged?() }
                    }
                    // Круг Б: снять своего курьера с заказа (как «Снять курьера» в кабинете).
                    if OrderCourierReleaseBlock.visible(o) {
                        OrderCourierReleaseBlock(order: o, orderId: o.id ?? vm.orderId) { note, err in
                            kcDone(note, err)
                        }
                    }
                    if let ch = o.changes, !ch.isEmpty { changesCard(ch) }
                    // Group — чтобы не наращивать число детей VStack (проверка типов Xcode).
                    Group {
                        itemsCard(o)
                        totalsCard(o)
                        // Круг Б: кешбэк покупателю (начислен / будет / почему нет) и «Начислить кешбэк».
                        if let cb = o.cashback, cb.status != nil {
                            OrderCashbackCard(block: cb, orderId: o.id ?? vm.orderId) { note, err in
                                kcDone(note, err)
                            }
                        }
                    }
                    clientCard(o)
                    logCard(o)
                }
                .padding(16)
            }
        }
        .background(Brand.bg.ignoresSafeArea())
        .navigationTitle(vm.order.map { "Заказ №\($0.dailyNumber ?? $0.id ?? vm.orderId)" } ?? "Заказ")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                // Заказ без покупателя (оформлен на кассе): писать некому — кнопку не показываем.
                if let o = vm.order, (o.clientId ?? 0) <= 0 || o.chatEnabled == false {
                    EmptyView()
                } else {
                    Button {
                        showChat = true
                    } label: {
                        chatToolbarIcon(unread: vm.order?.chatUnread ?? 0)
                    }
                    .accessibilityLabel("Чат с покупателем")
                }
            }
            // Печать заказа / кухонного тикета (AirPrint).
            ToolbarItem(placement: .navigationBarTrailing) {
                if let o = vm.order {
                    Button {
                        printError = OrderTicketPrint.present(o, orderId: vm.orderId)
                    } label: {
                        Image(systemName: "printer")
                    }
                    .accessibilityLabel("Печать заказа")
                }
            }
        }
        .errorAlert($printError)
        .sheet(isPresented: $showChat) {
            OrderChatView(orderId: vm.orderId)
        }
        .sheet(isPresented: $showEditSheet) {
            if let o = vm.order {
                OrderEditSheet(order: o, busy: vm.isActing) { reason, lines in
                    // Лист закрываем только после успеха: раньше он закрывался до
                    // ответа, и при обрыве связи или отказе набранные количества
                    // и причина пропадали — правку приходилось вводить заново.
                    Task {
                        if await vm.editItems(rev: o.rev ?? 0, reason: reason, lines: lines) {
                            showEditSheet = false
                            onChanged?()
                        } else if (vm.order?.rev ?? 0) != (o.rev ?? 0) {
                            // паритет с Android: заказ уже изменили (409) — лист закрываем.
                            // Иначе повторное «Сохранить» ушло бы с новой ревизией и
                            // старыми количествами и затёрло бы чужую правку.
                            // Алерт ошибки уходит вместе с листом — причину пишем на экране.
                            vm.actionNotice = "Заказ уже изменили — проверьте состав и повторите правку"
                            // Текст 409 уже сказан подсказкой выше — красной строкой его не
                            // дублируем (на экране было два сообщения об одном отказе).
                            vm.actionError = nil
                            showEditSheet = false
                        }
                    }
                }
                .errorAlert($vm.actionError)
            }
        }
        // Отмена — листом с готовыми причинами («Нет товара», «Закрываемся»…).
        // Лист закрывается только после успеха: при сбое причина не теряется.
        // Долг по наличным открыт, но курьер денег не брал — вторая кнопка с отметкой.
        .sheet(isPresented: $showCancelDialog) {
            OrderCancelSheet(reason: $cancelReason, cashRefusable: cashRefusable,
                             busy: vm.isActing, serverError: vm.actionError,
                             paid: vm.order?.paymentStatus == "paid",
                             paidAmount: vm.order?.total,
                             reasons: vm.cancelReasons ?? [], selectedCode: $cancelCode) { cashRefused in
                submitCancel(cashRefused: cashRefused)
            }
            .task { await vm.loadCancelReasons() }
        }
        .listState(vm.state, isEmpty: vm.order == nil,
                   emptyIcon: "bag", emptyTitle: "Заказ не найден",
                   retry: { Task { await vm.load() } })
        .refreshable { await vm.load() }
        .task { await vm.load() }
        // Круг И: причины отмены — заранее, до показа листа (лист не перестраивается).
        .task { await vm.loadCancelReasons() }
        // Карточка оставалась открытой, пока приложение было свёрнуто: клиент мог
        // отменить заказ, коллега — принять. Кнопки были от старого статуса, и
        // нажатие кончалось «Недопустимый переход». Перечитываем при возврате.
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
            // Пока открыт лист правки состава, не перечитываем: иначе сохранение
            // уйдёт с новой ревизией и старыми количествами и молча откатит правку коллеги.
            guard !showEditSheet else { return }
            Task { await vm.load() }
        }
        // А78: курьер Yumurta ищется или едет — перечитываем карточку раз в 15 с;
        // замена ждёт ответа клиента — раз в 10 с и сразу после срока ответа
        // (сервер продавцу об ответе push не шлёт). Только пока карточка на экране
        // и приложение не свёрнуто (task снимается сам).
        .task(id: poolPollKey) { await pollPool() }
        // Клиент отменил, курьер вернул, отмена в кассе — карточка обновляется сразу:
        // иначе заказ доготавливали и отдавали курьеру.
        .onReceive(NotificationCenter.default.publisher(for: .orderChangedPush)) { n in
            let raw = n.userInfo?["order_id"]
            let id = (raw as? String).flatMap { Int($0) } ?? raw as? Int
            guard id == vm.orderId, !showEditSheet else { return }
            Task { await vm.load() }
        }
        // Push pool_call по этому заказу при открытом приложении — сразу.
        .onReceive(NotificationCenter.default.publisher(for: .poolCallPush)) { n in
            let raw = n.userInfo?["order_id"]
            let id = (raw as? String).flatMap { Int($0) } ?? raw as? Int
            guard id == vm.orderId, !showEditSheet else { return }
            Task { await vm.load() }
        }
    }

    /// Круг Б: итог действия блока (снять курьера, кешбэк) — текст на экране, карточку перечитать.
    private func kcDone(_ note: String?, _ err: String?) {
        vm.actionNotice = note
        vm.actionError = err
        Task { @MainActor in
            DashboardViewModel.markOrdersChanged()
            await vm.load()
            onChanged?()
        }
    }

    private var poolPollKey: String {
        "\(vm.order?.poolCall?.call?.isLive == true)-\(substitutionPending)-\(scenePhase == .active)"
    }

    /// Есть замена, которая ждёт ответа клиента.
    private var substitutionPending: Bool {
        (vm.order?.items ?? []).contains { $0.substitute?.status == "pending" }
    }

    /// Ближайший срок ответа клиента по ждущим заменам.
    private var nearestSubstitutionDeadline: Date? {
        (vm.order?.items ?? [])
            .filter { $0.substitute?.status == "pending" }
            .compactMap { DateFmt.parse($0.substitute?.deadlineAt) }
            .min()
    }

    private func pollPool() async {
        guard scenePhase == .active else { return }
        while !Task.isCancelled {
            let poolLive = vm.order?.poolCall?.call?.isLive == true
            let subPending = substitutionPending
            guard poolLive || subPending else { return }
            var wait: Double = subPending ? 10 : 15
            // Срок ответа клиента истекает раньше следующего опроса — перечитываем
            // сразу после него (сервер решает по таймеру).
            if subPending, let left = nearestSubstitutionDeadline?.timeIntervalSinceNow, left > -1, left + 2 < wait {
                wait = max(1, left + 2)
            }
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            if Task.isCancelled { return }
            // Открыт лист правки состава — не перечитываем (см. willEnterForeground).
            guard !showEditSheet, !showCancelDialog else { continue }
            await vm.reloadSilently()
        }
    }

    /// Отмена из листа: причину сервер требует (422) — лист её уже проверил.
    private func submitCancel(cashRefused: Bool) {
        let r = cancelReason.trimmingCharacters(in: .whitespacesAndNewlines)
        // Круг И: причина из списка сервера — reason_code + комментарий; нет списка — прежний ввод.
        if let code = cancelCode, !(vm.cancelReasons ?? []).isEmpty {
            Task { @MainActor in
                if await vm.cancel(reasonCode: code, note: r, cashRefused: cashRefused) {
                    cancelReason = ""
                    cancelCode = nil
                    showCancelDialog = false
                    onChanged?()
                }
            }
            return
        }
        guard !r.isEmpty else { return }
        Task { @MainActor in
            if await vm.cancel(reason: r, cashRefused: cashRefused) {
                cancelReason = ""
                showCancelDialog = false
                onChanged?()
            }
        }
    }

    /// Круг И: значок чата; chat_unread > 0 — красная точка с числом.
    private func chatToolbarIcon(unread: Int) -> some View {
        Image(systemName: "bubble.left.and.bubble.right")
            .overlay(alignment: .topTrailing) {
                if unread > 0 {
                    Text(unread > 99 ? "99+" : String(unread))
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 4)
                        .background(Capsule().fill(Brand.red))
                        .offset(x: 10, y: -8)
                }
            }
    }

    /// Подпись кнопки действия: пока именно этот запрос идёт — крутилка и «Отправляем…».
    @ViewBuilder
    private func busyLabel(_ title: String, key: String) -> some View {
        if vm.isActing && vm.actingKey == key {
            HStack(spacing: 8) {
                ProgressView().tint(.white)
                Text("Отправляем…")
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(title): отправляем")
        } else {
            Text(title)
        }
    }

    // ── Шапка ────────────────────────────────────────────────────────────────
    private func headerCard(_ o: OrderDetail) -> some View {
        SectionCard {
            HStack {
                // П-26.7: подпись статуса сервера (status_title), иначе словарь приложения.
                StatusBadge(text: o.statusText(o.status), color: OrderStatuses.color(o.status))
                if o.paymentStatus == "paid" { StatusBadge(text: "Оплачен", color: Brand.green) }
                // Деньги по заказу вернули — без бейджа заказ выглядел просто неоплаченным.
                if o.paymentStatus == "refunded" { StatusBadge(text: PaymentLabels.status("refunded"), color: Brand.amber) }
                // К-18: наличные за заказ ещё у курьера — без бейджа заказ выглядел
                // просто неоплаченным, и деньги с курьера легко забыть спросить.
                if o.paymentStatus == "awaiting_courier_cash" {
                    StatusBadge(text: PaymentLabels.status("awaiting_courier_cash"), color: Brand.amber)
                }
                Spacer()
                Text(DateFmt.short(o.createdAt)).font(.caption).foregroundColor(Brand.muted)
            }
            // Предзаказ — сразу под статусом и крупно: время «к которому»
            // решает, когда готовить, а строка в середине карточки терялась.
            // Group: у SectionCard не больше 10 прямых детей ViewBuilder (таргет iOS 16).
            Group {
                if let pre = o.preorderAt, !pre.isEmpty {
                    preorderBanner(pre)
                }
                // П-94.19: срок готовности, который назвал продавец («Будет готов к ЧЧ:ММ») — пока заказ в работе.
                if let hm = readyHm(o.readyAt), ["new", "accepted", "preparing"].contains(o.status ?? "") {
                    Label("Будет готов к \(hm)", systemImage: "clock")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(Brand.green)
                }
                // «Найти в городе»: бронь — до какого времени держать и код, который назовёт клиент.
                if let rsv = o.reserveLabel {
                    Label(rsv, systemImage: "lock.fill")
                        .font(.subheadline.weight(.bold))
                        .foregroundColor(Brand.accent)
                }
            }
            InfoRow(label: "Получение", value: PaymentLabels.delivery(o.deliveryType))
            InfoRow(label: "Оплата", value: PaymentLabels.type(o.paymentType, delivery: o.deliveryType))
            // паритет с Android: «нужна сдача с …» (payment_note, cart.php change_from) —
            // курьеру нужно знать заранее; раньше на iPhone не показывалось.
            if ((o.paymentType ?? "").isEmpty || o.paymentType == "cash"), let note = o.paymentNote, !note.isEmpty {
                // Как на Android: «5000,5» / «5000 р» → «5 000,50 ₽»; иной текст — как есть.
                InfoRow(label: "Сдача с", value: OrderTicketPrint.changeFromText(note))
            }
            // А60/П-23.8: строка адреса и квартира/подъезд/этаж/домофон — из
            // address_text/address_details; без них — прежний разбор address.
            if !o.addressLine.isEmpty {
                InfoRow(label: "Адрес", value: o.addressLine)
            }
            if !o.addressExtras.isEmpty {
                InfoRow(label: "Детали", value: o.addressExtras)
            }
            if let table = o.tableNumber, !table.isEmpty {
                InfoRow(label: "Стол", value: table)
            }
            commentBlock(o)
            if let reason = o.cancelReason, !reason.isEmpty {
                InfoRow(label: "Причина отмены", value: reason)
            }
        }
    }

    private func preorderBanner(_ pre: String) -> some View {
        Label("Ко времени: " + DateFmt.wall(pre), systemImage: "clock.fill")
            .font(.headline)
            .foregroundColor(Brand.amber)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(Brand.amber.opacity(0.15))
            .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    /// А63: комментарий клиента к записи приходит отдельно (client_comment) —
    /// показываем его своей строкой «Комментарий клиента».
    @ViewBuilder
    private func commentBlock(_ o: OrderDetail) -> some View {
        let note = orderNote(o)
        if !note.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text("Комментарий").font(.subheadline).foregroundColor(Brand.muted)
                Text(note).font(.subheadline).foregroundColor(Brand.text)
            }
        }
        if let cc = o.clientComment?.trimmingCharacters(in: .whitespacesAndNewlines), !cc.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text("Комментарий клиента").font(.subheadline).foregroundColor(Brand.muted)
                Text(cc).font(.subheadline.weight(.semibold)).foregroundColor(Brand.text)
            }
        }
    }

    /// Тот же текст клиента сервер дописывает хвостом в comment
    /// (« · Комментарий: …») — убираем хвост, чтобы не показывать дважды.
    private func orderNote(_ o: OrderDetail) -> String {
        let c = o.comment ?? ""
        guard let cc = o.clientComment, !cc.isEmpty else { return c }
        let tail = " · Комментарий: " + cc
        guard c.hasSuffix(tail) else { return c }
        return String(c.dropLast(tail.count))
    }

    /// Круг К: запись перенесена — перечитать карточку и сказать об этом.
    private func rescheduled() {
        Task {
            await vm.load()
            vm.actionNotice = "Запись перенесена"
            onChanged?()
        }
    }

    // ── Действия по статусу ──────────────────────────────────────────────────
    private func actionsCard(_ o: OrderDetail) -> some View {
        // Смена статуса и отмена — разные права внутри «Заказов»: сборщику
        // статусы нужны, а отменять заказ он не должен.
        // Заказ-бронь жилья: статусами управляет раздел «Брони» на сайте, и
        // сервер переходы отсюда отклоняет. Кнопки, которые всё равно вернут
        // ошибку, не показываем — вместо них состояние брони.
        let lodging = o.lodging
        // «Передать в доставку» у самовывоза и заказа в зале переводило заказ
        // в «В пути»: клиент видел курьера, которого нет. Таким заказам после
        // «Готов» остаётся только «Выполнен».
        let noCourier = o.deliveryType == "pickup" || o.deliveryType == "dine_in"
        // Паритет с Android: курьер Yumurta уже вызван (вызов жив) — «Передать
        // в доставку» руками не нужна: заказ уйдёт «в путь», когда курьер нажмёт
        // «Забрал» (CourierPool), как в вебе.
        let poolLive = o.poolCall?.call?.isLive == true
        // Круг И: у записи на услугу «Готовится»/«Готов» сервер не принимает (422) — цикл ведётся в «Записях».
        let isAppt = o.isAppointment == true
        let next: [String] = (lodging == nil && Session.shared.can("orders.status"))
            ? OrderStatuses.next(o.status).filter { !(noCourier && $0 == "in_delivery") }
                .filter { !(isAppt && ($0 == "preparing" || $0 == "ready")) }
                .filter { !(poolLive && $0 == "in_delivery") }
                .filter { !(poolLive && $0 == "done") } : []   // Круг Г: при живом вызове сервер отвечает 409
        // паритет с Android: «В пути» тоже отменяется, если курьера на заказе нет
        // (не назначали или он вернул заказ) — seller.php, /cancel.
        let noCourierOnRoute = o.status == "in_delivery" && (o.courierId ?? 0) <= 0
        // Круг Г: «в пути» при живом вызове курьера Yumurta сервер не отменяет (409) — кнопку не показываем.
        let poolHolds = poolLive && o.status == "in_delivery"
        let cancellable = lodging == nil && (OrderStatuses.canCancel(o.status) || noCourierOnRoute)
            && Session.shared.can("orders.cancel") && !poolHolds
        let poolHint = lodging == nil && poolLive && (o.status == "ready" || o.status == "in_delivery")
        // К-65: ближайший ждущий курс; кнопка, пока заказ не закрыт и есть право.
        // Разбито на шаги: длинная цепочка в одном тернарном выражении — риск таймаута проверки типов в Xcode 26.
        let canServe: Bool = lodging == nil && o.status != "done" && o.status != "cancelled"
            && Session.shared.can("orders.status")
        let waitingCourses: [Int] = (o.items ?? []).filter { $0.courseWait == true }.compactMap { $0.course }
        let serveNext: Int? = canServe ? waitingCourses.filter { (1...5).contains($0) }.min() : nil
        return Group {
            if let lg = lodging {
                VStack(alignment: .leading, spacing: 4) {
                    Text([lg.unitTitle?.isEmpty == false ? lg.unitTitle! : nil, lg.datesText]
                            .compactMap { $0 }.joined(separator: " · "))
                        .font(.subheadline).foregroundColor(Brand.text)
                    Text("Бронь: " + lg.statusText
                         + (lg.roomsValue > 1 ? ", номеров \(lg.roomsValue)" : ""))
                        .font(.caption).foregroundColor(Brand.muted)
                    Text("Заезд, выезд и отмену отмечайте в кабинете на сайте — раздел «Брони». "
                         + "Заказ закроется сам на выезде гостя.")
                        .font(.caption).foregroundColor(Brand.muted)
                        .padding(.top, 2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if poolHint {
                Text(poolHolds
                     ? "Сначала снимите курьера: пока он на заказе, «Выполнен» и отмена недоступны."
                     : "Сначала снимите курьера: пока он на заказе, «Выполнен» недоступен.")
                    .font(.footnote)
                    .foregroundColor(Brand.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if isAppt && lodging == nil && o.status == "accepted" && next.isEmpty {
                Text("Статус записи ведите в разделе «Записи»")
                    .font(.footnote)
                    .foregroundColor(Brand.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            // Круг К: перенос записи на другое окно той же услуги.
            if isAppt && lodging == nil && (o.status == "new" || o.status == "accepted")
                && Session.shared.can("orders.status") {
                OrderRescheduleButton(orderId: vm.orderId) { rescheduled() }
            }
            if !next.isEmpty || cancellable || serveNext != nil {
                VStack(spacing: 8) {
                    if let course = serveNext {
                        Button {
                            Task { if await vm.serveCourse(course) { onChanged?() } }
                        } label: {
                            busyLabel("Подать курс \(course)", key: "course")
                                .font(.headline)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 13)
                        }
                        .background(Brand.accent)
                        .foregroundColor(Brand.onFill)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .disabled(vm.isActing)
                    }
                    ForEach(next, id: \.self) { status in
                        statusButton(status)
                    }
                    // Правка состава: не оказалось товара — уменьшаем количество,
                    // сервер пересчитывает сумму, клиент видит, что изменилось.
                    if lodging == nil, Session.shared.can("orders.status"), (o.canEdit ?? false), (o.items ?? []).contains(where: { ($0.lineId ?? 0) > 0 }) {
                        Button {
                            showEditSheet = true
                        } label: {
                            Text("Изменить состав заказа")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 11)
                        }
                        .background(Brand.accent.opacity(0.15))
                        .foregroundColor(Brand.accent)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .disabled(vm.isActing)
                    }
                    if cancellable {
                        Button {
                            vm.actionError = nil   // в листе — только ошибка этой отмены
                            showCancelDialog = true
                        } label: {
                            Text("Отменить заказ")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 11)
                        }
                        .background(Brand.red.opacity(0.15))
                        .foregroundColor(Brand.red)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .disabled(vm.isActing)
                    }
                }
            }
        }
    }

    /// Кнопка смены статуса. «Принять»/«Готовится» (не бронь жилья) сначала спрашивают срок
    /// «Будет готов через N мин» (П-94.19); «Без срока» — прежний запрос без prep_minutes.
    private func statusButton(_ status: String) -> some View {
        // Предзаказ (preorder_at) готовят ко времени — срок «через N мин» не спрашиваем.
        let isPreorder = !(vm.order?.preorderAt ?? "").isEmpty
        let asksPrep = status == "accepted" && vm.order?.lodging == nil && !isPreorder
        return Button {
            if asksPrep { prepPickStatus = status } else { runStatus(status, prep: nil) }
        } label: {
            busyLabel(OrderStatuses.actionLabel(status), key: status)
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
        }
        .background(status == "done" ? Brand.green : Brand.accent)
        .foregroundColor(Brand.onFill)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .disabled(vm.isActing)
        .confirmationDialog("Будет готов через", isPresented: prepDialogShown(status), titleVisibility: .visible) {
            ForEach([10, 15, 20, 30, 45, 60], id: \.self) { m in
                Button("\(m) мин") { runStatus(status, prep: m) }
            }
            Button("Без срока") { runStatus(status, prep: nil) }
            Button("Отмена", role: .cancel) {}
        }
    }

    private func prepDialogShown(_ status: String) -> Binding<Bool> {
        Binding(get: { prepPickStatus == status },
                set: { shown in if !shown && prepPickStatus == status { prepPickStatus = nil } })
    }

    private func runStatus(_ status: String, prep: Int?) {
        prepPickStatus = nil
        Task { if await vm.setStatus(status, prepMinutes: prep) { onChanged?() } }
    }

    /// «ЧЧ:ММ» из ISO со смещением города («2026-12-02T19:00:00+03:00») — без разбора даты: время по часам заведения.
    private func readyHm(_ iso: String?) -> String? {
        guard let s = iso, s.count >= 16 else { return nil }
        let chars = Array(s)
        guard chars[10] == "T" || chars[10] == " " else { return nil }
        let hm = String(chars[11..<16])
        let parts = hm.split(separator: ":")
        guard parts.count == 2, parts.allSatisfy({ part in part.count == 2 && part.allSatisfy({ ch in ch.isNumber }) }) else { return nil }
        return hm
    }

    // ── Позиции ──────────────────────────────────────────────────────────────
    private func itemsCard(_ o: OrderDetail) -> some View {
        SectionCard(title: "Состав заказа") {
            ForEach(o.items ?? []) { item in
                // modifiers — разбор JSON при каждом обращении: раньше он шёл
                // (число добавок + 1) раз на строку при каждой перерисовке.
                let mods = item.modifiers
                VStack(alignment: .leading, spacing: 3) {
                    if item.quantityChanged {
                        Text("изменено: было \(qtyString(item.qtyOrdered))\(unitSuffix(item.unit))")
                            .font(.caption)
                            .foregroundColor(Brand.accent)
                    }
                    HStack(alignment: .top) {
                        Text(item.name ?? "Позиция")
                            .font(.subheadline.weight(.medium))
                            .foregroundColor(Brand.text)
                        Spacer()
                        // паритет с Android: у весового товара единица рядом с количеством
                        // («×0,375 кг»), иначе читалось как штуки.
                        Text("×\(qtyString(item.qty))\(item.unit == "шт" ? "" : unitSuffix(item.unit))")
                            .font(.subheadline)
                            .foregroundColor(Brand.muted)
                        Text(Money.rub(item.price))
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(Brand.text)
                    }
                    if item.courseWait == true {
                        Text(item.course.map { "Курс \($0) — ждёт подачи" } ?? "Ждёт подачи")
                            .font(.caption)
                            .foregroundColor(Brand.accent)
                    }
                    ForEach(mods.indices, id: \.self) { i in
                        let m = mods[i]
                        Text("+ \(m.name)\(m.price.map { p in p > 0 ? " (" + Money.rub(p) + ")" : "" } ?? "")")
                            .font(.caption)
                            .foregroundColor(Brand.muted)
                    }
                    // П-72 п.4: выбор клиента, замена и её статус под позицией.
                    SubstitutionItemRow(
                        item: item,
                        orderStatus: o.status,
                        clientPhone: o.clientPhone,
                        // Сервер требует orders.status; у брони жилья замен нет (not_supported).
                        canAct: o.lodging == nil && Session.shared.can("orders.status"),
                        busy: vm.isActing,
                        onPropose: { itemId, productId, qty in await vm.proposeSubstitute(itemId: itemId, productId: productId, qty: qty) },
                        onRevoke: { itemId in await vm.revokeSubstitute(itemId: itemId) }
                    )
                }
                .padding(.vertical, 3)
            }
        }
    }

    private func unitSuffix(_ u: String?) -> String {
        guard let u = u, !u.isEmpty else { return "" }
        return " " + u
    }

    // ── Что изменилось в заказе (то же видит клиент) ─────────────────────────
    private func changesCard(_ changes: [OrderChangeEntry]) -> some View {
        SectionCard(title: "Изменения заказа") {
            Text("Это же видит клиент в своём заказе.")
                .font(.caption)
                .foregroundColor(Brand.muted)
            ForEach(changes) { ch in
                VStack(alignment: .leading, spacing: 3) {
                    Divider().overlay(Brand.border)
                    // Время правки приходит «2026-10-14 12:00:00» — показываем как в
                    // остальной карточке («14 окт, 12:00»), а не сырой строкой сервера.
                    Text(joinedNonEmpty([DateFmt.short(ch.at), ch.actor], separator: " · "))
                        .font(.caption)
                        .foregroundColor(Brand.muted)
                    ForEach(ch.lines ?? []) { l in
                        Text(changeLineText(l))
                            .font(.subheadline)
                            .foregroundColor(Brand.text)
                    }
                    if let r = ch.reason, !r.isEmpty {
                        Text("Причина: \(r)").font(.caption).foregroundColor(Brand.muted)
                    }
                    InfoRow(label: "Сумма заказа",
                            value: Money.rub(ch.totalBefore) + " → " + Money.rub(ch.totalAfter))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func changeLineText(_ l: OrderChangeLine) -> String {
        let unit = unitSuffix(l.unit)
        let before = qtyString(l.qtyBefore) + unit
        let after = qtyString(l.qtyAfter) + unit
        let name = l.name ?? "Позиция"
        return l.op == "remove" ? "\(name) — убрано (было \(before))" : "\(name): \(before) → \(after)"
    }

    private func qtyString(_ qty: Decimal?) -> String {
        // «0,7 кг», а не «0.7»: дробь по-русски, как в остальных экранах.
        QtyFmt.qty(qty ?? 1)
    }

    /// Какая акция дала скидку (разбор promotions_json); пусто — строк нет.
    @ViewBuilder
    private func promoRows(_ o: OrderDetail) -> some View {
        let list = o.appliedPromotions.filter { $0.discount > 0 || $0.freeDelivery }
        ForEach(Array(list.enumerated()), id: \.offset) { _, a in
            InfoRow(label: "в т.ч. акция «\(a.name)»", value: promoValue(a))
        }
    }

    private func promoValue(_ a: OrderAppliedPromo) -> String {
        if a.discount > 0 { return "−" + Money.rub(a.discount) }
        return "бесплатная доставка"
    }

    // ── Суммы ────────────────────────────────────────────────────────────────
    private func totalsCard(_ o: OrderDetail) -> some View {
        SectionCard {
            InfoRow(label: "Товары", value: Money.rub(o.subtotal))
            if let d = o.deliveryPrice, d > 0 { InfoRow(label: "Доставка", value: Money.rub(d)) }
            if let f = o.serviceFee, f > 0 { InfoRow(label: "Сервисный сбор", value: Money.rub(f)) }
            if let disc = o.discount, disc > 0 { InfoRow(label: "Скидка", value: "−" + Money.rub(disc)) }
            promoRows(o)
            if let t = o.tip, t > 0 { InfoRow(label: "Чаевые курьеру", value: "+" + Money.rub(t)) }
            // Без этой строки итог не сходился с разбивкой (см. комментарий в модели).
            if let pts = o.pointsSpent, pts > 0 { InfoRow(label: "Оплачено баллами", value: "−" + Money.rub(pts)) }
            if let promo = o.promoCode, !promo.isEmpty { InfoRow(label: "Промокод", value: promo) }
            Divider().overlay(Brand.border)
            HStack {
                Text("Итого").font(.headline).foregroundColor(Brand.text)
                Spacer()
                Text(Money.rub(o.total)).font(.headline).foregroundColor(Brand.text)
            }
        }
    }

    // ── Клиент ───────────────────────────────────────────────────────────────
    private func clientCard(_ o: OrderDetail) -> some View {
        Group {
            if o.client != nil || o.clientPhone != nil || o.leaveAtDoor == true || o.noCall == true
                || !(o.recipientName ?? "").isEmpty || !(o.recipientPhone ?? "").isEmpty {
                SectionCard(title: "Клиент") {
                    if o.leaveAtDoor == true {
                        Label("Оставить у двери", systemImage: "door.left.hand.closed")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(Brand.green)
                    }
                    if o.noCall == true {
                        Label("Не звонить", systemImage: "phone.down.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(Brand.red)
                            .accessibilityLabel("Покупатель просит не звонить")
                    }
                    if let rn = o.recipientName, !rn.isEmpty {
                        InfoRow(label: "Получатель", value: rn)
                    }
                    if let rp = o.recipientPhone, !rp.isEmpty,
                       let rurl = URL(string: "tel://" + rp.filter { "+0123456789".contains($0) }) {
                        Link(destination: rurl) {
                            HStack {
                                Image(systemName: "phone.fill")
                                Text(rp).font(.subheadline.weight(.semibold))
                                Spacer()
                                Text("Позвонить получателю").font(.caption).foregroundColor(Brand.muted)
                            }
                            .foregroundColor(Brand.green)
                        }
                    }
                    if let name = o.client, !name.isEmpty {
                        InfoRow(label: "Имя", value: name)
                    }
                    if let phone = o.clientPhone, !phone.isEmpty,
                       let url = URL(string: "tel://" + phone.filter { "+0123456789".contains($0) }) {
                        Link(destination: url) {
                            HStack {
                                Image(systemName: "phone.fill")
                                Text(phone).font(.subheadline.weight(.semibold))
                                Spacer()
                                Text("Позвонить").font(.caption).foregroundColor(Brand.muted)
                            }
                            .foregroundColor(Brand.green)
                        }
                    }
                }
            }
        }
    }

    // ── Лог статусов ─────────────────────────────────────────────────────────
    private func logCard(_ o: OrderDetail) -> some View {
        Group {
            if let log = o.log, !log.isEmpty {
                SectionCard(title: "История статусов") {
                    ForEach(log) { entry in
                        HStack(alignment: .top, spacing: 8) {
                            Circle()
                                .fill(OrderStatuses.color(entry.status))
                                .frame(width: 8, height: 8)
                                .padding(.top, 5)
                            VStack(alignment: .leading, spacing: 2) {
                                // П-26.7: журнал подписан словарём сервера (status_titles).
                                Text(o.statusText(entry.status))
                                    .font(.subheadline.weight(.medium))
                                    .foregroundColor(Brand.text)
                                if let c = entry.comment, !c.isEmpty {
                                    Text(c).font(.caption).foregroundColor(Brand.muted)
                                }
                            }
                            Spacer()
                            Text(DateFmt.short(entry.createdAt))
                                .font(.caption)
                                .foregroundColor(Brand.muted)
                        }
                    }
                }
            }
        }
    }
}

// ============================================================================
//  Правка состава заказа.
//
//  Меняется ТОЛЬКО количество: цена — не поле сотрудника, иначе история правок
//  перестаёт быть честной, а у персонала появляется способ «дарить» скидки.
//  0 убирает позицию; убрать все позиции нельзя — для этого есть отмена заказа.
//  Итог считает сервер, здесь показываем лишь предварительную сумму товаров.
// ============================================================================
struct OrderEditSheet: View {
    let order: OrderDetail
    let busy: Bool
    /// (причина, [(id строки, новое количество)]) — только изменённые строки.
    let onSave: (String, [(id: Int, qty: Decimal)]) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var qty: [Int: String] = [:]
    @State private var reason: String = ""

    private var editable: [OrderItem] { (order.items ?? []).filter { ($0.lineId ?? 0) > 0 } }

    private func parsed(_ it: OrderItem) -> Decimal? {
        let raw = (qty[it.lineId ?? 0] ?? "").replacingOccurrences(of: ",", with: ".")
            .trimmingCharacters(in: .whitespaces)
        if raw.isEmpty { return 0 }
        // Целиком, а не начало строки: «2,,5» раньше читалось как 2, «1 5» — как 1.
        // Пробел внутри количества — опечатка («1 5»), а не разряды: не угадываем.
        guard !raw.contains(" "), let d = Money.strict(raw, maxFraction: 3), d >= 0 else { return nil }
        return d
    }

    private var goods: Decimal {
        // Как сервер (core/OrderEdit.php): каждая строка округляется до копейки, потом сумма.
        // Количество штучных товаров сервер ещё приведёт к правилу товара — поэтому «≈».
        editable.reduce(Decimal(0)) { acc, it in
            var raw = (it.price ?? 0) * (parsed(it) ?? 0)
            var line = Decimal()
            NSDecimalRound(&line, &raw, 2, .plain)
            return acc + line
        }
    }
    private var allValid: Bool { editable.allSatisfy { parsed($0) != nil } }
    private var anyLeft: Bool { editable.contains { (parsed($0) ?? 0) > 0 } }
    private var changed: Bool { editable.contains { parsed($0) != ($0.qty ?? 0) } }
    /// паритет с Android: сервер (core/OrderEdit.php, paid_increase) у оплаченного заказа
    /// и у заказа с наличными у курьера разрешает только уменьшать количество —
    /// раньше отказ приходил уже после «Сохранить».
    private var increased: Bool {
        let onlyDecrease = order.paymentStatus == "paid" || order.paymentStatus == "awaiting_courier_cash"
        guard onlyDecrease else { return false }
        return editable.contains { it in
            guard let q = parsed(it) else { return false }
            return q > (it.qty ?? 0)
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("Меняется только количество. Поставьте 0, чтобы убрать позицию. "
                         + "Сумму пересчитает сервер, клиент увидит, что именно изменилось.")
                        .font(.caption)
                        .foregroundColor(Brand.muted)
                }
                Section("Позиции") {
                    ForEach(editable) { it in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(it.name ?? "Позиция").font(.subheadline)
                                Text(Money.rub(it.price) + " / " + ((it.unit?.isEmpty == false) ? it.unit! : "шт"))
                                    .font(.caption).foregroundColor(Brand.muted)
                            }
                            Spacer()
                            TextField("0", text: Binding(
                                get: { qty[it.lineId ?? 0] ?? "" },
                                set: { qty[it.lineId ?? 0] = $0 }
                            ))
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 90)
                            .foregroundColor(parsed(it) == nil ? Brand.red : Brand.text)
                        }
                    }
                }
                Section {
                    HStack {
                        Text("Товары после правки")
                        Spacer()
                        Text("≈ \(Money.rub(goods))").fontWeight(.semibold)
                    }
                    if !anyLeft {
                        Text("Нельзя убрать все позиции — отмените заказ целиком.")
                            .font(.caption).foregroundColor(Brand.red)
                    }
                    if order.paymentStatus == "paid" {
                        Text("Заказ уже оплачен: разницу нужно вернуть клиенту отдельно.")
                            .font(.caption).foregroundColor(Brand.red)
                    }
                    if increased {
                        Text("Заказ уже оплачен — количество можно только уменьшить.")
                            .font(.caption).foregroundColor(Brand.red)
                    }
                }
                Section("Причина (увидит клиент)") {
                    TextField("Например: не оказалось нужного количества", text: $reason)
                }
            }
            .navigationTitle("Изменить состав")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Закрыть") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Сохранить") {
                        let lines: [(id: Int, qty: Decimal)] = editable.compactMap { it in
                            guard let q = parsed(it), q != (it.qty ?? 0), let lid = it.lineId else { return nil }
                            return (id: lid, qty: q)
                        }
                        onSave(reason.trimmingCharacters(in: .whitespacesAndNewlines), lines)
                    }
                    .disabled(busy || !allValid || !changed || !anyLeft || increased)
                }
            }
            .onAppear {
                for it in editable {
                    qty[it.lineId ?? 0] = qtyText(it.qty ?? 0)
                }
            }
        }
    }

    /// «1» вместо «1.000», «0,7» вместо «0.700» — с запятой, как на русской
    /// клавиатуре: правка «0.7» запятой давала «0.7,5» и красное поле.
    private func qtyText(_ v: Decimal) -> String {
        if v == Decimal(Int(truncating: v as NSDecimalNumber)) {
            return "\(Int(truncating: v as NSDecimalNumber))"
        }
        return "\(v)".replacingOccurrences(of: ".", with: ",")
    }
}

// ============================================================================
//  Отмена заказа: готовые причины одним нажатием + своя (её увидит клиент).
//  Раньше — алерт с пустым полем: причину каждый раз набирали руками.
//  Лист закрывает вызывающий — только после успеха (причина не теряется).
// ============================================================================
struct OrderCancelSheet: View {
    @Binding var reason: String
    let cashRefusable: Bool
    let busy: Bool
    /// Отказ сервера по этой отмене (409/422…) — показываем прямо в листе.
    let serverError: String?
    /// Круг Г: заказ оплачен (payment_status = paid) и его сумма — отмена деньги не вернёт.
    var paid: Bool = false
    var paidAmount: Decimal?
    /// Круг И: причины с сервера (label). Пусто — прежний ввод (быстрые причины + своя).
    var reasons: [CancelReasonItem] = []
    var selectedCode: Binding<String?> = .constant(nil)
    /// cashRefused: «Отменить: курьер деньги не брал».
    let onConfirm: (Bool) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var localError: String?

    static let quickReasons = ["Нет товара", "Закрываемся", "Большая загрузка",
                               "Не дозвонились до клиента", "Клиент попросил отменить"]

    private var trimmed: String { reason.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var paidWarningText: String {
        // Сервер знает причины отмены — он сам создаёт заявку на возврат оплаченного онлайн заказа.
        if !reasons.isEmpty {
            return "Если заказ оплачен онлайн, заявка на возврат создастся автоматически — возврат проведёт модератор"
        }
        if let a = paidAmount, a > 0 {
            return "Заказ оплачен (\(Money.rub(a))) — деньги покупателю автоматически не вернутся, оформите возврат"
        }
        return "Заказ оплачен — деньги покупателю автоматически не вернутся, оформите возврат"
    }

    var body: some View {
        NavigationStack {
            Form {
                if paid {
                    Section {
                        Text(paidWarningText)
                            .font(.footnote.weight(.semibold))
                            .foregroundColor(Brand.red)
                    }
                    .listRowBackground(Brand.card)
                }
                if reasons.isEmpty {
                    legacyReasonSections
                } else {
                    serverReasonSections
                }
                Section {
                    confirmButton("Отменить заказ", cashRefused: false)
                    if cashRefusable {
                        confirmButton("Отменить: курьер деньги не брал", cashRefused: true)
                    }
                }
                .listRowBackground(Brand.card)
            }
            .scrollContentBackground(.hidden)
            .background(Brand.bg.ignoresSafeArea())
            .navigationTitle("Отменить заказ")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Закрыть") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .interactiveDismissDisabled(busy)
    }

    /// Прежний ввод: быстрые причины и своя (сервер без списка причин).
    @ViewBuilder
    private var legacyReasonSections: some View {
        Section {
            WrapHStack(spacing: 8, lineSpacing: 8) {
                ForEach(Self.quickReasons, id: \.self) { r in
                    FilterChip(title: r, selected: trimmed == r) {
                        reason = r
                        localError = nil
                    }
                    .accessibilityHint("Подставить эту причину")
                }
            }
            .padding(.vertical, 4)
        } header: {
            Text("Быстрая причина")
        }
        .listRowBackground(Brand.card)
        Section {
            TextField("Причина отмены", text: $reason, axis: .vertical)
                .lineLimit(1...4)
            if let e = localError ?? serverError {
                Text(e).font(.footnote).foregroundColor(Brand.red)
            }
        } header: {
            Text("Причина")
        } footer: {
            Text("Её увидит клиент")
        }
        .listRowBackground(Brand.card)
    }

    /// Круг И: причины с сервера (label) и необязательный комментарий (его видит только заведение).
    @ViewBuilder
    private var serverReasonSections: some View {
        Section {
            ForEach(reasons) { item in
                Button {
                    selectedCode.wrappedValue = item.code
                    localError = nil
                } label: {
                    HStack {
                        Text(item.label).foregroundColor(Brand.text)
                        Spacer()
                        if selectedCode.wrappedValue == item.code {
                            Image(systemName: "checkmark").foregroundColor(Brand.accent)
                        }
                    }
                }
            }
        } header: {
            Text("Причина отмены")
        }
        .listRowBackground(Brand.card)
        Section {
            TextField("Комментарий (необязательно)", text: $reason, axis: .vertical)
                .lineLimit(1...4)
            if let e = localError ?? serverError {
                Text(e).font(.footnote).foregroundColor(Brand.red)
            }
        }
        .listRowBackground(Brand.card)
    }

    private func confirmButton(_ title: String, cashRefused: Bool) -> some View {
        Button(role: .destructive) {
            confirm(cashRefused: cashRefused)
        } label: {
            HStack(spacing: 8) {
                if busy { ProgressView() }
                Text(busy ? "Отменяем…" : title).fontWeight(.semibold)
            }
            .frame(maxWidth: .infinity)
        }
        .disabled(busy)
    }

    private func confirm(cashRefused: Bool) {
        // Круг И: список с сервера — нужна выбранная причина, комментарий не обязателен.
        if !reasons.isEmpty {
            guard selectedCode.wrappedValue != nil else {
                localError = "Выберите причину отмены"
                return
            }
            localError = nil
            onConfirm(cashRefused)
            return
        }
        // Причину сервер требует (422) — проверяем сразу.
        guard !trimmed.isEmpty else {
            localError = "Укажите причину отмены"
            return
        }
        localError = nil
        onConfirm(cashRefused)
    }
}
