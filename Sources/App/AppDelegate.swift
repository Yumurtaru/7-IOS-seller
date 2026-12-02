import UIKit
import UserNotifications

/// Push продавца идёт ПРЯМЫМ APNs — ровно так же, как в приложении покупателя.
///
/// Почему не Firebase. Раньше здесь был FCM, и приложение брало токен у Firebase.
/// Но Firebase стартовал только при наличии GoogleService-Info.plist, а этого файла
/// в проекте нет — он клался из переменной окружения Codemagic, которой не было.
/// Значит токен не появлялся никогда и на сервер не уходил ничего.
/// Вдобавок сервер (core/Push.php) для iOS шлёт напрямую в APNs и ждёт СЫРОЙ
/// device-токен, а не токен FCM — с токеном FCM доставка не сработала бы в любом случае.
///
/// Теперь: device-токен APNs → hex-строка → POST /api/v1/push/register,
/// platform = "ios_seller" (у приложения продавца свой apns-topic на сервере).
/// Ключ .p8 на сервере общий для всей команды разработчика — заводить ничего не нужно.
final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        KeyboardDoneBar.install()   // «Готово» над цифровой клавиатурой
        InstallMark.checkOnce()   // новая установка после удаления: токены Keychain прежнего человека стираются
        // Кэш картинок (AsyncImage → общий URLCache, по умолчанию ~0,5 МБ / 10 МБ):
        // фото товаров качались заново при каждой прокрутке. API его не трогает.
        URLCache.shared = URLCache(memoryCapacity: 30 * 1024 * 1024, diskCapacity: 100 * 1024 * 1024)

        // При запуске окно разрешения НЕ показываем безусловно: после входа его
        // запрашивает LoginView (PushManager.requestAuthorization), так приложение
        // появляется в «Настройки → Уведомления». Здесь — только регистрация токена,
        // если разрешение уже есть; и разовый запрос тем, кто уже вошёл и ни разу
        // не отвечал (обновился со старой версии).
        syncPushAuthOnLaunch()

        // Холодный старт по тапу на уведомление: разбираем payload сразу. Запуск в
        // фоне тихим push (applicationState == .background) заказ не открывает.
        if application.applicationState != .background,
           let remote = launchOptions?[.remoteNotification] as? [AnyHashable: Any] {
            Task { @MainActor in DeepLinkRouter.shared.handlePush(userInfo: remote) }
        }
        return true
    }

    private func syncPushAuthOnLaunch() {
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            let status = settings.authorizationStatus
            Task { @MainActor in
                PushManager.shared.refreshAuthorizationStatus()
                switch status {
                case .authorized, .provisional, .ephemeral:
                    UIApplication.shared.registerForRemoteNotifications()
                case .notDetermined:
                    if Session.shared.isLoggedIn {
                        Self.askPushAuth()
                    }
                default:
                    break
                }
            }
        }
    }

    func requestPushAuth() { Self.askPushAuth() }

    /// Без экземпляра: при @UIApplicationDelegateAdaptor `UIApplication.shared.delegate as? AppDelegate` — nil.
    static func askPushAuth() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
            DispatchQueue.main.async {
                PushManager.shared.refreshAuthorizationStatus()
                guard granted else { return }
                UIApplication.shared.registerForRemoteNotifications()
            }
        }
    }

    /// Возврат в приложение: перечитываем разрешение (могли включить в «Настройках»).
    func applicationDidBecomeActive(_ application: UIApplication) {
        PushManager.shared.refreshAuthorizationStatus()
        PushManager.shared.retryPendingUnbind()   // круг Г: отвязка токена после выхода без сети
    }

    /// APNs-токен → hex-строка → на бэкенд.
    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        PushManager.shared.setDeviceToken(deviceToken.map { String(format: "%02x", $0) }.joined())
        Task { await PushManager.shared.registerIfPossible() }
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        // Раньше ошибка глушилась, и отказ Apple выдать токен выглядел снаружи
        // так же, как «уведомления просто не приходят». Теперь текст видно
        // в «Ещё → Уведомления»: без токена push невозможен в принципе.
        PushManager.shared.reportAPNsFailure(error)
    }

    /// Показ уведомления, когда приложение открыто: уважаем локальные тумблеры категорий,
    /// новый заказ дополнительно озвучиваем «кассовым» сигналом.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        let info = notification.request.content.userInfo
        // А66: ответ поддержки площадки при открытом приложении — сразу
        // обновляем бейдж «Техподдержка», а открытый чат забирает новое.
        // Показ самого уведомления ниже — как раньше.
        if (info["type"] as? String) == "support_message" {
            let pushShop = Self.pushShopId(info)
            Task { @MainActor in
                ShopSupportUnreadStore.shared.forceRefresh()
                // Открыт чат точки A, а ответ пришёл точке B — чужую переписку не опрашиваем.
                if Self.supportPushIsForActiveShop(pushShop) {
                    ShopSupportViewModel.liveOnScreen?.pollNow()
                }
            }
        }
        // А78 «Курьеры Yumurta»: открытые карточка заказа и вызова перечитываются
        // сразу (курьер принял, на месте, доставил…), не дожидаясь опроса.
        if (info["type"] as? String) == "pool_call" {
            var payload: [AnyHashable: Any] = [:]
            for k in ["call_id", "order_id", "event", "shop_id"] { if let v = info[k] { payload[k] = v } }
            Task { @MainActor in
                NotificationCenter.default.post(name: .poolCallPush, object: nil, userInfo: payload)
            }
        }
        // Заказ изменился не у нас (клиент отменил, курьер вернул, отмена в кассе):
        // открытые карточка и лента перечитываются сразу, счётчик новых — тоже.
        // Раньше карточка «Готовится» висела с кнопкой «Готов» до ручного обновления.
        let changedType = info["type"] as? String
        if changedType == "order_cancelled" || changedType == "order_returned" || changedType == "pos_cancel"
            || changedType == "order_substitution_answer" {
            var payload: [AnyHashable: Any] = [:]
            for k in ["order_id", "shop_id", "type"] { if let v = info[k] { payload[k] = v } }
            Task { @MainActor in
                NotificationCenter.default.post(name: .orderChangedPush, object: nil, userInfo: payload)
                await NewOrderPoller.shared.tick()
            }
        }
        // Новая бронь стола (или отмена гостем) на открытом приложении: открытый список
        // «Брони столов» перечитывается сам — раньше брони не было до «потянуть вниз».
        if (info["type"] as? String) == "reservation" {
            Task { @MainActor in
                NotificationCenter.default.post(name: .reservationPush, object: nil)
            }
        }
        // Круг Л: push чата заказа будит открытый чат сразу, даже если тумблер
        // «Сообщения в чате» выключен (баннер при этом гасится ниже, как раньше).
        if (info["type"] as? String) == "order_chat", !DeepLinkRouter.isBuyerPush(info) {
            let rawChatOrder = info["order_id"]
            let chatOrderId = (rawChatOrder as? String).flatMap { Int($0) } ?? rawChatOrder as? Int
            Task { @MainActor in
                if let chatOrderId, let live = OrderChatViewModel.liveOnScreen, live.orderId == chatOrderId {
                    live.pollNow()
                }
            }
        }
        // Круг Н (П-103): покупатель написал заведению (_aud=seller) — значок раздела и список обновляются
        // сразу, открытая переписка забирает новое без баннера (он гасится ниже), даже при выключенном тумблере чата.
        if (info["type"] as? String) == "shop_message", !DeepLinkRouter.isBuyerPush(info) {
            let rawThread = info["thread_id"]
            let threadId = (rawThread as? String).flatMap { Int($0.trimmingCharacters(in: .whitespaces)) } ?? rawThread as? Int
            Task { @MainActor in
                BuyerMessagesUnreadStore.shared.forceRefresh()
                NotificationCenter.default.post(name: .buyerMessagesPush, object: nil)
                if let threadId, let live = BuyerChatViewModel.liveOnScreen, live.threadId == threadId {
                    live.pollNow()
                }
            }
        }
        let category = PushManager.shared.category(forType: info["type"] as? String,
                                                   kind: info["kind"] as? String)
        guard PushManager.shared.isEnabled(category) else { completionHandler([]); return }
        // Паритет с Android: push покупателю (владелец заказывает с того же номера) —
        // не наш, он есть в приложении покупателя; здесь он звенел плашкой поверх работы.
        guard !DeepLinkRouter.isBuyerPush(info) else { completionHandler([]); return }
        Task { @MainActor in
            // Push адресован другому пользователю (data.user_id, токен остался
            // от прежнего аккаунта на этом телефоне) — не показываем его плашку.
            if DeepLinkRouter.shared.isForeign(info) { completionHandler([]); return }
            // Сообщение в чате, который открыт прямо сейчас (тот же заказ / открытая
            // «Техподдержка»): баннер не нужен — чат сразу подтягивает новое.
            let msgType = info["type"] as? String
            if msgType == "order_chat" {
                let raw = info["order_id"]
                let oid = (raw as? String).flatMap { Int($0) } ?? raw as? Int
                if let oid, let live = OrderChatViewModel.liveOnScreen, live.orderId == oid {
                    // Круг Л: продавческий push уже разбудил чат выше — второй опрос не нужен.
                    if DeepLinkRouter.isBuyerPush(info) { live.pollNow() }
                    completionHandler([])
                    return
                }
            }
            // Круг Н: переписка с этим покупателем открыта прямо сейчас — баннер не нужен
            // (она уже забрала новое выше). Другая переписка — баннер как обычно.
            if msgType == "shop_message" {
                let raw = info["thread_id"]
                let tid = (raw as? String).flatMap { Int($0.trimmingCharacters(in: .whitespaces)) } ?? raw as? Int
                if let tid, let live = BuyerChatViewModel.liveOnScreen, live.threadId == tid {
                    completionHandler([])
                    return
                }
            }
            // Баннер гасим, только если открытый чат — той же точки, что в push (shop_id):
            // ответ другой точке человек иначе не увидит нигде.
            if msgType == "support_message", ShopSupportViewModel.liveOnScreen != nil,
               Self.supportPushIsForActiveShop(Self.pushShopId(info)) {
                completionHandler([])
                return
            }
            // pos_cancel, order_cancelled, order_returned — тоже категория заказов, но
            // это не новый заказ: без «кассового» звонка, обычная плашка со звуком (ниже).
            if msgType == "new_order" {
                // Новый заказ звенит поллер (свой «кассовый» сигнал) — звук
                // из push повторял бы его. Звонок — по номеру заказа из push
                // (не звенел ли он уже), см. announcePushedOrder.
                completionHandler([.banner, .list])
                let rawShop = info["shop_id"]
                let shopId = (rawShop as? String).flatMap { Int($0) } ?? rawShop as? Int
                let rawOrder = info["order_id"]
                let orderId = (rawOrder as? String).flatMap { Int($0) } ?? rawOrder as? Int
                await NewOrderPoller.shared.announcePushedOrder(shopId: shopId, orderId: orderId)
                return
            }
            completionHandler([.banner, .sound, .badge])
        }
    }

    /// Тап по уведомлению → deep link на экран.
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        // E1: пуш «Вышла новая версия» (type = app_update) — по нажатию открываем ссылку на магазин.
        if let storeURL = Self.appUpdateURL(info) {
            // completionHandler-вариант: в Task Xcode 26 выбирает async-перегрузку open(_:) и требует await.
            Task { @MainActor in UIApplication.shared.open(storeURL, options: [:], completionHandler: nil) }
        } else {
            Task { @MainActor in DeepLinkRouter.shared.handlePush(userInfo: info) }
        }
        completionHandler()
    }

    /// shop_id из push (строка или число); nil — старый сервер не прислал.
    nonisolated static func pushShopId(_ info: [AnyHashable: Any]) -> Int? {
        let raw = info["shop_id"]
        if let s = raw as? String { return Int(s) }
        if let n = raw as? Int { return n }
        return nil
    }

    /// push поддержки относится к активной точке (или точка в push неизвестна).
    @MainActor static func supportPushIsForActiveShop(_ pushShop: Int?) -> Bool {
        guard let pushShop else { return true }
        guard let cur = Session.shared.activeShopId else { return true }
        return pushShop == cur
    }

    /// Ссылка из пуша app_update: только http/https. Другой тип или ссылка негодна — nil (обычное поведение).
    nonisolated static func appUpdateURL(_ info: [AnyHashable: Any]) -> URL? {
        guard (info["type"] as? String) == "app_update",
              let raw = (info["url"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host != nil else { return nil }
        return url
    }

    /// Тихий/фоновый data-push — подтверждаем и обновляем счётчик заказов.
    func application(_ application: UIApplication,
                     didReceiveRemoteNotification userInfo: [AnyHashable: Any],
                     fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void) {
        // tick() может идти до минуты (сессия), а у фонового push ~30 с: гонка с
        // таймером 25 с, completionHandler — ровно один раз, проигравшая задача отменяется.
        Task { @MainActor in
            await withTaskGroup(of: Void.self) { group in
                group.addTask { await NewOrderPoller.shared.tick() }
                group.addTask { _ = try? await Task.sleep(nanoseconds: 25_000_000_000) }
                _ = await group.next()
                // Ответ системе — сразу по первому результату: группа ещё ждёт отменённую задачу,
                // а она может не отреагировать на отмену вовремя.
                completionHandler(.newData)
                group.cancelAll()
            }
        }
    }
}
