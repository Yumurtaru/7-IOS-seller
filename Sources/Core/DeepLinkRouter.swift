import Foundation
import Combine

/// Маршрутизация тапа по push-уведомлению: data.type + data.order_id → экран.
@MainActor
final class DeepLinkRouter: ObservableObject {
    static let shared = DeepLinkRouter()

    /// Запрошенная вкладка: "dashboard" | "orders" | "products" | "bookings" | "wallet" | "more"
    @Published var requestedTab: String?
    /// Открыть деталь заказа (после переключения вкладки).
    @Published var openOrderId: Int?
    /// Открыть чат внутри детали заказа.
    @Published var openChatForOrderId: Int?
    /// Открыть деталь возврата.
    @Published var openReturnId: Int?
    /// Раздел «Ещё», открываемый из push: "security" (audit) | "reservations" (бронь стола)
    /// | "support" (сообщение поддержки площадки, support_message).
    @Published var openSection: String?
    /// А78 «Курьеры Yumurta»: push pool_call без заказа — id вызова для карточки
    /// в разделе (0 — расчёты с курьерами, event settlement). Забирает PoolView.
    @Published var openPoolCallId: Int?
    /// Push product_hidden (товар скрыт модератором): открыть карточку товара. Забирает ProductsView.
    @Published var openProductId: Int?
    /// Круг Н (П-103): push shop_message (_aud=seller) — переписка покупателя с заведением по thread_id.
    /// Забирает экран «Сообщения покупателей».
    @Published var openBuyerThreadId: Int?

    private init() {}

    /// Тап по push, пока не вошли (сессия истекла, вышли): запоминаем вместе с
    /// получателем (data.user_id) и временем. После входа открываем, только если
    /// вошёл тот же пользователь и прошло меньше суток (паритет с Android DeepLink.pending).
    private struct PendingPush {
        let info: [AnyHashable: Any]
        let userId: Int?
        let at: Date
    }
    private var pendingPush: PendingPush?
    private static let pendingTTL: TimeInterval = 24 * 3600

    private nonisolated static func pushUserId(_ userInfo: [AnyHashable: Any]) -> Int? {
        let raw = userInfo["user_id"]
        let uid = (raw as? String).flatMap { Int($0.trimmingCharacters(in: .whitespaces)) } ?? raw as? Int
        guard let uid, uid > 0 else { return nil }
        return uid
    }

    /// Вызывается после входа: отложенный тап обрабатывается только для того же пользователя.
    func flushPending() {
        guard let p = pendingPush else { return }
        pendingPush = nil
        guard Session.shared.isLoggedIn, Date().timeIntervalSince(p.at) < Self.pendingTTL else { return }
        if let uid = p.userId, let me = Session.shared.user?.id, me > 0, me != uid { return }
        handlePush(userInfo: p.info)
    }

    /// Последний обработанный push и когда. На холодном старте один и тот же
    /// тап приходит дважды (launchOptions и didReceive): с shop_id это давало
    /// два переключения магазина и две перестройки вкладок поверх заказа.
    private var lastPushKey: String?
    private var lastPushAt = Date.distantPast

    /// Смена магазина или выход: id заказа прежнего магазина не должен открыться потом.
    func reset() {
        requestedTab = nil; openOrderId = nil; openChatForOrderId = nil; openReturnId = nil; openSection = nil
        openPoolCallId = nil
        openProductId = nil
        openBuyerThreadId = nil
        pendingPush = nil   // выход или смена магазина: отложенный тап не оставляем
    }

    /// Push чужого аккаунта: сервер кладёт в data.user_id получателя (строкой).
    /// Токен мог остаться за прежним аккаунтом на этом телефоне (повтор из очереди,
    /// вход другого сотрудника) — его заказ и чат не показываем и не открываем.
    /// Нет user_id (старый сервер) или не знаем, кто вошёл, — как раньше.
    func isForeign(_ userInfo: [AnyHashable: Any]) -> Bool {
        let raw = userInfo["user_id"]
        let uid = (raw as? String).flatMap { Int($0.trimmingCharacters(in: .whitespaces)) } ?? raw as? Int
        guard let uid, uid > 0, Session.shared.isLoggedIn else { return false }
        guard let me = Session.shared.user?.id, me > 0 else { return false }
        return me != uid
    }

    /// Push ПОКУПАТЕЛЮ (паритет с Android Push.isBuyerPush). Сервер (Push::toUser)
    /// шлёт по всем токенам пользователя, и владелец, который сам заказывает с того
    /// же номера, получал здесь «Заказ готов», статус своего возврата, чат с
    /// заведением — а тап вёл в «Возвраты»/«Заказы» своего магазина («не найден»).
    /// Типы — по ответу сайта на П-21 (ОТВЕТЫ-САЙТА.md): у push продавцу с
    /// заказом/бронью/чатом есть shop_id, у покупательских — нет.
    nonisolated static func isBuyerPush(_ info: [AnyHashable: Any]) -> Bool {
        func str(_ key: String) -> String? {
            if let s = info[key] as? String {
                let t = s.trimmingCharacters(in: .whitespaces)
                return t.isEmpty ? nil : t
            }
            if let n = info[key] as? Int { return String(n) }
            return nil
        }
        let hasShop = str("shop_id") != nil
        switch str("type") ?? "" {
        case "order_status", "order_changed", "booking_reminder", "return", "support",
             "new_shop", "shop_reopened", "abandoned_cart", "bonus_expiring", "campaign",
             "group_cart", "wallet_correction":
            return true
        case "order_chat", "reservation":
            return !hasShop
        // Круг Н: shop_message — и покупателю, и заведению. Сервер вырезает _aud перед отправкой, поэтому
        // push заведения отличает только shop_type; сюда относится только покупательский (без shop_type).
        case "shop_message":
            return str("shop_type") == nil
        case "":
            // Без type: у продавца это kind=approval и screen=lodging_bookings — их не трогаем.
            guard str("kind") == nil else { return false }
            let screen = str("screen")
            // screen "order" без type — статус записи/заказа покупателя (ServiceBooking.php).
            if screen == "trips" || screen == "wallet" || screen == "order" { return true }
            if str("ad_id") != nil || str("product_id") != nil { return true }
            return str("order_id") != nil && !hasShop && screen == nil
        default:
            return false
        }
    }

    /// Обработка userInfo push-уведомления (данные из Push::toUser/fcmV1).
    func handlePush(userInfo: [AnyHashable: Any]) {
        // Не вошли — запоминаем с получателем (см. PendingPush): после входа откроем
        // только тому же пользователю, чужой вход переход сбросит.
        guard Session.shared.isLoggedIn else {
            // Покупательский push (тот же телефон) не копим; остальной ждёт входа.
            if !Self.isBuyerPush(userInfo) {
                pendingPush = PendingPush(info: userInfo, userId: Self.pushUserId(userInfo), at: Date())
            }
            return
        }
        // Чужой push (прежний аккаунт) — просто открытое приложение, без перехода.
        if isForeign(userInfo) { return }
        // Push покупателю (тот же аккаунт заказывает как клиент) — просто открываем приложение.
        if Self.isBuyerPush(userInfo) { return }
        let type = userInfo["type"] as? String
        let orderId = (userInfo["order_id"] as? String).flatMap(Int.init)
            ?? userInfo["order_id"] as? Int
        let returnId = (userInfo["return_id"] as? String).flatMap(Int.init)
            ?? userInfo["return_id"] as? Int
        let shopId = (userInfo["shop_id"] as? String).flatMap(Int.init)
            ?? userInfo["shop_id"] as? Int
        let productId = (userInfo["product_id"] as? String).flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            ?? userInfo["product_id"] as? Int
        let docId = (userInfo["doc_id"] as? String).flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            ?? userInfo["doc_id"] as? Int
        // Круг Н: shop_message — id переписки (строкой).
        let threadId = (userInfo["thread_id"] as? String).flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            ?? userInfo["thread_id"] as? Int

        // П-21.1: push без type — переход по ключу screen (бронь жилья).
        let screen = userInfo["screen"] as? String
        // Круг Г: audit + action=loss_digest — недельная сводка потерь («Контроль потерь»).
        let action = userInfo["action"] as? String
        // А78: pool_call — вызов курьера Yumurta (call_id, event).
        let callId = (userInfo["call_id"] as? String).flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            ?? userInfo["call_id"] as? Int

        // П-28.1/2: у push жилья и отзывов свой id (booking_id, review_id) — два
        // разных уведомления подряд не должны считаться одним повтором.
        let extraId = "\(userInfo["booking_id"] ?? "")|\(userInfo["review_id"] ?? "")|\(userInfo["call_id"] ?? "")|\(userInfo["event"] ?? "")|\(userInfo["thread_id"] ?? "")"
        let key = "\(type ?? "")|\(screen ?? "")|\(orderId ?? 0)|\(returnId ?? 0)|\(shopId ?? 0)|\(extraId)"
        if key == lastPushKey, Date().timeIntervalSince(lastPushAt) < 5 { return }
        lastPushKey = key
        lastPushAt = Date()

        guard let sid = shopId else {
            route(type: type, orderId: orderId, returnId: returnId, screen: screen, callId: callId, productId: productId, docId: docId, action: action, threadId: threadId); return
        }
        // Push другого магазина (ответ на заявку №17): сначала переключаем
        // магазин — иначе заказ открывался в чужом и был «не найден».
        // На холодном старте ждём, пока bootstrap узнает активный магазин.
        Task { @MainActor in
            let s = Session.shared
            // До 20 с, а не 5: на медленной сети список магазинов приходил позже,
            // сверка пропускалась, и заказ открывался в чужом магазине («не найден»).
            // Ошибка загрузки (bootError) — ждать нечего, идём как раньше.
            var waited = 0
            while s.activeShopId == nil && s.isLoggedIn && s.bootError == nil && waited < 200 {
                try? await Task.sleep(nanoseconds: 100_000_000); waited += 1
            }
            // Вышли из аккаунта, пока ждали, — переход не оставляем следующему входу.
            guard s.isLoggedIn else { return }
            // Идёт переключение, начатое из меню, — ждём его конца: иначе второе
            // переключение отбрасывалось, и переход по push терялся.
            var waitedSwitch = 0
            while s.switching && waitedSwitch < 150 {
                try? await Task.sleep(nanoseconds: 100_000_000); waitedSwitch += 1
            }
            if let active = s.activeShopId, active != sid {
                // Магазина нет в списке этого аккаунта (доступ сняли, push от
                // прежнего входа) — заказ чужого магазина в текущем не открываем:
                // раньше экран показывал «не найден» или 403.
                // Магазин мог появиться уже после запуска (создали, дали доступ) —
                // один раз перечитываем список, прежде чем отказаться от перехода.
                if !s.shops.contains(where: { $0.shopId == sid }) { await s.refreshShops() }
                guard s.shops.contains(where: { $0.shopId == sid }) else {
                    // Не молчим: человек нажал уведомление и ничего не произошло.
                    let other = (userInfo["shop_name"] as? String).flatMap { $0.isEmpty ? nil : "«\($0)»" } ?? "другой точки"
                    let mine = s.activeShop?.name.flatMap { $0.isEmpty ? nil : "«\($0)»" } ?? "текущей точке"
                    s.bootError = "Уведомление точки \(other) — переключиться нельзя, доступ только к \(mine)"
                    return
                }
                await s.switchShop(to: sid)
                guard s.activeShopId == sid else { return }   // не переключилось — ошибку покажет bootError
            }
            route(type: type, orderId: orderId, returnId: returnId, screen: screen, callId: callId, productId: productId, docId: docId, action: action, threadId: threadId)
        }
    }

    /// Сначала «полезная нагрузка», вкладка — последней: подписчики видят её целиком.
    /// Неизвестный type (и push без перехода: approval, пустой data) — просто
    /// открытое приложение.
    private func route(type: String?, orderId: Int?, returnId: Int?, screen: String? = nil, callId: Int? = nil, productId: Int? = nil, docId: Int? = nil, action: String? = nil, threadId: Int? = nil) {
        switch type {
        // А58/П-21.1: «курьер не смог доставить» (order_returned), отмена заказа
        // и сбой передачи на кассу — тоже про конкретный заказ: открываем его.
        // Раньше такие push просто открывали приложение.
        // А516: pos_cancel «Отмените заказ в кассе» — карточка этого заказа.
        // П-94.3: order_substitution_answer — ответ покупателя на замену, тоже открывает заказ.
        case "new_order", "order_returned", "order_cancelled", "pos_failed", "pos_rejected", "pos_cancel",
             "order_substitution_answer":
            openOrderId = orderId
            requestedTab = "orders"
        case "order_chat":
            openChatForOrderId = orderId
            openOrderId = orderId
            requestedTab = "orders"
        case "new_return", "return":
            openReturnId = returnId
            requestedTab = "more"
        // Тревога безопасности и новая бронь стола раньше только открывали
        // приложение: ведём в «Ещё» → «Безопасность» / «Брони столов».
        case "audit":
            // Круг Г: недельная сводка потерь — «Контроль потерь», остальные тревоги — «Безопасность».
            openSection = action == "loss_digest" ? "loss" : "security"
            requestedTab = "more"
        case "reservation":
            openSection = "reservations"
            requestedTab = "more"
        // А66: ответ поддержки площадки организации — «Ещё» → «Техподдержка».
        // Push другой организации сюда приходит уже после переключения (shop_id
        // выше). Прежний тип "support" (обращение покупателя) не трогаем.
        case "support_message":
            openSection = "support"
            requestedTab = "more"
        // Круг Н (П-103): покупатель написал заведению — «Ещё» → «Сообщения покупателей» → переписка.
        // Без права «Заказы» MoreView гасит переход (раздела нет).
        case "shop_message":
            openBuyerThreadId = (threadId ?? 0) > 0 ? threadId : nil
            openSection = "buyer_messages"
            requestedTab = "more"
        // П-28.1: push жилья продавцу (новая бронь, отмена) — вкладка «Брони»
        // (у жилья это вкладка заказов). Открыть конкретную бронь экран пока
        // не умеет — открываем список. Другой магазин уже переключён выше (shop_id).
        // Круг И: lodging_unmarked — «заезд не отмечен» (screen=lodging_bookings, booking_id) — тот же список броней.
        case "lodging_booking_new", "lodging_booking_cancelled", "lodging_unmarked":
            if Session.shared.shopType == "lodging" { requestedTab = "orders" }
        // Заявка на длительную аренду — «Ещё» → «Длительная аренда».
        case "lodging_long_request":
            if Session.shared.shopType == "lodging" {
                openSection = "lodging_long"
                requestedTab = "more"
            }
        // А78 «Курьеры Yumurta»: pool_call + event (accepted, arrived, released,
        // delivered, failed, expired, settlement). По заказу — карточка заказа
        // (там блок вызова); вызов без заказа — его карточка в разделе;
        // settlement (call_id 0) — «Расчёты» раздела.
        case "pool_call":
            if let o = orderId, o > 0 {
                openOrderId = o
                requestedTab = "orders"
            } else if Session.shared.can("orders") {
                openPoolCallId = max(0, callId ?? 0)
                openSection = "pool"
                requestedTab = "more"
            }
        // П-28.2: новый отзыв (одобрен модератором) — «Ещё» → «Отзывы».
        // Круг И: review_status (отзыв отклонён модератором) — тот же раздел «Отзывы».
        case "new_review", "review_status":
            openSection = "reviews"
            requestedTab = "more"
        // Не удался автоплатёж подписки — вкладка «Кошелёк» (нет права finance — вкладки нет, MainTabView гасит переход).
        // Круг Д: стоп приёма / низкий баланс / пополнение — тоже «Кошелёк».
        case "subscription_failed", "wallet_blocked", "wallet_low", "wallet_topup":
            requestedTab = "wallet"
        // Товар скрыт модератором — карточка товара (у услуг и жилья карточки товара нет — только вкладка).
        // Круг И: shop_status (статус заведения изменён модератором: status, reason) — «Настройки магазина».
        case "shop_status":
            openSection = "shop_settings"
            requestedTab = "more"
        case "product_hidden":
            if Session.shared.shopType != "service" && Session.shared.shopType != "lodging",
               let p = productId, p > 0 { openProductId = p }
            requestedTab = "products"
        // Отзыв на стол/заведение — «Ещё» → «Отзывы».
        case "table_review":
            openSection = "reviews"
            requestedTab = "more"
        // Заказы, не переданные на кассу (pos_dropped): отдельного экрана интеграции в
        // приложении нет — ведём во вкладку заказов, где видны такие заказы.
        case "pos_dropped":
            requestedTab = "orders"
        // Публикация организации / документы — «Настройки магазина».
        case "shop_published", "shop_publish_returned", "org_document":
            openSection = "shop_settings"
            requestedTab = "more"
        // Автозаказ поставщику — «Закупки».
        case "purchase_autoorder":
            openSection = "purchases"
            requestedTab = "more"
        // Круг В: «Меркурий» (VetisWork::notify: новые ВСД, 6 ч / 2 ч до срока, просрочка, ошибка
        // гашения, сводка) — «Ещё» → «Меркурий (ВСД)». Без права «Склад» MoreView гасит переход.
        case "vetis":
            openSection = "vetis"
            requestedTab = "more"
        // Круг В, п. 7: ЭДО (Edo::notify: новый УПД/УКД, ждёт подписи, ответ не отправлен,
        // аннулирован/отклонён) — «Ещё» → «ЭДО (входящие)». Без права «Склад» MoreView гасит переход.
        case "edo":
            openSection = "edo"
            requestedTab = "more"
        // Круг В, п. 8: «Честный ЗНАК» (Crpt::notifyShop: документ принят/отклонён, черновик с кассы,
        // срок вывода) — «Ещё» → «Честный ЗНАК». Без права «Склад» MoreView гасит переход.
        // Push кег (screen=marking без doc_id) — вкладка «Кеги и краны»; с doc_id — «Документы».
        case "crpt":
            openSection = (docId ?? 0) > 0 ? "marking" : "marking_kegs"
            requestedTab = "more"
        // Круг Г: «Кешбэк не начислен» — «Программа лояльности».
        case "loyalty_missed":
            openSection = "loyalty"
            requestedTab = "more"
        // Сдача наличных курьером не принята — это решение по деньгам курьера, а не расчёты
        // курьеров площадки (раньше вело в «Курьеры Yumurta»): открываем «Курьеры» заведения, где «Сдача наличных».
        case "handover_rejected":
            if Session.shared.can("couriers") {
                openSection = "couriers"
                requestedTab = "more"
            }
        case nil:
            // П-21.1: screen "lodging_bookings" + booking_id — вкладка «Брони»
            // (у жилья это вкладка заказов). У другого типа организации такой
            // вкладки нет — тогда просто открываем приложение.
            if screen == "lodging_bookings" && Session.shared.shopType == "lodging" {
                requestedTab = "orders"
            }
            // Круг И: push без type, но с screen=wallet — «Кошелёк».
            if screen == "wallet" { requestedTab = "wallet" }
        default:
            break
        }
    }

    /// 80-SI-1: id из ссылки — только ASCII-цифры, 1…9 цифр, > 0. «0», «-5», «+7», «12abc»
    /// и пустое раньше проходили через Int.init (или давали 0/отрицательное) и уходили на сервер.
    nonisolated static func linkId(_ s: String?) -> Int? {
        guard let t = s, !t.isEmpty, t.count <= 9,
              t.unicodeScalars.allSatisfy({ $0.value >= 48 && $0.value <= 57 }),
              let n = Int(t), n > 0 else { return nil }
        return n
    }

    /// Custom scheme: yumurta-business://orders/123, yumurta-business://returns/5
    func handle(url: URL) {
        guard Session.shared.isLoggedIn else { return }   // как и push: без входа не копим переход
        let parts = url.pathComponents.filter { $0 != "/" }
        let host = url.host ?? parts.first ?? ""
        let idPart = host == url.host ? parts.first : (parts.count > 1 ? parts[1] : nil)
        switch host.lowercased() {
        case "orders":
            requestedTab = "orders"
            openOrderId = Self.linkId(idPart)
        case "returns":
            requestedTab = "more"
            openReturnId = Self.linkId(idPart)
        case "wallet":
            requestedTab = "wallet"
        default:
            break
        }
    }
}
