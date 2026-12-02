import Foundation
import Combine
import AudioToolbox
import UserNotifications
import UIKit

/// Настройки сигнала заказов (UserDefaults; тумблеры — «Ещё → Уведомления»).
/// Отдельный тип без актора: ключи читают и поллер, и @AppStorage во вью.
enum OrderAlertPrefs {
    static let repeatRingKey = "orders_repeat_ring"
    static let keepScreenOnKey = "orders_keep_screen_on"
    /// Повторять сигнал раз в минуту, пока есть непринятые заказы (по умолчанию — да;
    /// у жилья — нет: брони ждут часами и остаются «новыми» до заселения, как на Android).
    static var defaultRepeatRing: Bool { OrderStatuses.shopType != "lodging" }
    static var repeatRing: Bool { UserDefaults.standard.object(forKey: repeatRingKey) as? Bool ?? defaultRepeatRing }
    /// Не гасить экран, пока открыта вкладка «Заказы» (по умолчанию — нет).
    static var keepScreenOn: Bool { UserDefaults.standard.object(forKey: keepScreenOnKey) as? Bool ?? false }
}

/// Поллинг новых заказов: GET /api/seller/orders/new-count каждые 30 с в foreground.
/// Звонок (как на кассе) — по last_new_id сервера (номер самого свежего нового заказа),
/// на старом сервере без поля — по росту счётчика. Плюс бейдж приложения.
/// Бейдж не сбрасывается сам — только когда новых заказов реально нет.
@MainActor
final class NewOrderPoller: ObservableObject {
    static let shared = NewOrderPoller()

    @Published private(set) var newCount = 0
    /// Нет связи с сервером: два опроса подряд не прошли или iOS сообщает, что сети нет.
    /// Раньше сбой опроса глушился молча — тишина выглядела как «заказов нет».
    @Published private(set) var connectionLost = false
    /// Когда счётчик в последний раз пришёл с сервера («Последнее обновление в HH:mm»).
    @Published private(set) var lastOkAt: Date?
    /// Сколько опросов подряд не прошло.
    private var failStreak = 0
    /// Самый свежий заказ, по которому уже звенели (last_new_id / order_id из push).
    /// «Один приняли — один пришёл» давало то же число новых и тишину; номер растёт всегда.
    private var lastRungNewId = 0
    /// Сервер хоть раз прислал last_new_id (новый сервер): звонок по номеру, а не по числу.
    private var serverHasLastNewId = false
    /// last_new_id последнего успешного опроса (0 — новых нет).
    private var serverLastNewId = 0
    /// Последний опрос прошёл успешно (для решения по push «новый заказ»).
    private var lastTickOK = false
    /// После смены магазина повторный сигнал не звенит сразу — сначала минута тишины.
    private var quietUntil = Date.distantPast
    /// Повторный сигнал по непринятым — не чаще раза в минуту.
    private static let repeatInterval: TimeInterval = 60
    private var timer: Timer?
    private var lastAnnounced = 0
    /// Номер «эпохи»: ответ, пришедший после выхода или смены магазина, не применяем.
    private var epoch = 0
    /// Первый ответ после смены магазина — точка отсчёта, а не «рост» (без звонка).
    private var baselineNext = false
    /// Когда последний раз звенели (поллер или push «новый заказ»): один заказ —
    /// один звонок, даже если его заметили и push, и опрос счётчика.
    private var lastRingAt = Date.distantPast
    /// Сколько push «новый заказ» пришло на открытом приложении. Список заказов
    /// перечитывается по нему: число новых могло не измениться (прежний новый
    /// приняли на кассе/станции), и нового заказа в ленте не было.
    @Published private(set) var pushArrivals = 0
    /// Эпоха, для которой сейчас идёт запрос счётчика (nil — запроса нет).
    private var tickInFlightEpoch: Int?

    private init() {
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.start() }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.willResignActiveNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            // Запрос, оборванный уходом в фон, не должен глушить опрос при возврате.
            Task { @MainActor in self?.stop(); self?.tickInFlightEpoch = nil }
        }
        // Сеть пропала — полоса «Нет связи» сразу, не ждём двух опросов;
        // вернулась — опрос сразу, а не через 30 с.
        NotificationCenter.default.addObserver(forName: NetworkMonitor.changedNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.networkChanged() }
        }
    }

    private func networkChanged() {
        updateConnectionLost()
        guard timer != nil, !NetworkMonitor.shared.isOffline, tickInFlightEpoch != epoch else { return }
        tickInFlightEpoch = epoch
        Task { await tick() }
    }

    /// Полоса «Нет связи»: только тем, кто видит заказы, и только пока опрос идёт (приложение открыто).
    private func updateConnectionLost() {
        let lost = Session.shared.isLoggedIn && Session.shared.can("orders")
            && (failStreak >= 2 || (timer != nil && NetworkMonitor.shared.isOffline))
        if lost != connectionLost { connectionLost = lost }
    }

    func start() {
        // П-28.5: сервер может ставить бейдж (число новых заказов) в push для
        // ios_seller. При каждом возврате в приложение бейдж сверяется с живым
        // счётчиком (tick ниже). Не вошли (сессия истекла) — счётчика нет:
        // бейдж из push иначе висел бы на иконке, пока не войдут.
        guard Session.shared.isLoggedIn else { Self.setAppBadge(0); return }
        stop()
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { _ in
            Task { @MainActor in await NewOrderPoller.shared.tick() }
        }
        timer?.tolerance = 5
        updateConnectionLost()
        // При запуске start() зовут почти разом didBecomeActive и MainTabView
        // (а при смене магазина — shopChanged и пересозданные вкладки): уходило
        // 2–3 одинаковых GET new-count. Запрос этой эпохи уже идёт — второй не шлём.
        if tickInFlightEpoch != epoch {
            tickInFlightEpoch = epoch   // сразу: второй start() может прийти до запуска Task
            Task { await tick() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private static func isConnectivityError(_ error: Error) -> Bool {
        if let e = error as? APIError {
            switch e {
            case .network, .timeout: return true
            case .http(let c): return c >= 500
            default: return false
            }
        }
        return error is URLError
    }

    func tick() async {
        let my = epoch
        tickInFlightEpoch = my
        defer { if tickInFlightEpoch == my { tickInFlightEpoch = nil } }
        guard Session.shared.isLoggedIn else { return }
        // Сотрудник без права «Заказы»: счётчик закрыт (403) — раньше запрос
        // уходил каждые 30 с впустую, а бейдж иконки оставался от прежних прав.
        guard Session.shared.can("orders") else {
            newCount = 0; lastAnnounced = 0; Self.setAppBadge(0)
            failStreak = 0; updateConnectionLost()
            return
        }
        lastTickOK = false
        let data: NewCountData
        do {
            data = try await API.shared.newOrdersCount()
        } catch {
            guard my == epoch else { return }
            // Отмена (уход в фон) — не сбой связи.
            if error is CancellationError || (error as? URLError)?.code == .cancelled { return }
            // Как на Android (isConnectivityError): сбой связи — только нет сети/таймаут/5xx.
            // 403 (права сняли), 429, 4xx и ошибка разбора — не «нет связи».
            guard Self.isConnectivityError(error) else { return }
            failStreak += 1
            // Связь пропала подтверждённо (второй сбой подряд) — разово вибрация,
            // чтобы заметили и без взгляда на экран.
            if failStreak == 2 && UIApplication.shared.applicationState == .active {
                AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
            }
            updateConnectionLost()
            return
        }
        guard my == epoch, Session.shared.isLoggedIn else { return }
        failStreak = 0
        lastOkAt = Date()
        lastTickOK = true
        updateConnectionLost()
        let n = data.new ?? 0
        let baseline = baselineNext
        baselineNext = false
        let ring: Bool
        if let lid = data.lastNewId {
            serverHasLastNewId = true
            serverLastNewId = lid
            ring = !baseline && lid > lastRungNewId
            if lid > lastRungNewId { lastRungNewId = lid }
        } else {
            ring = !baseline && n > lastAnnounced
        }
        newCount = n
        lastAnnounced = n
        Self.setAppBadge(n)
        guard PushManager.shared.isEnabled(.newOrder), !baseline else { return }
        if ring {
            playNewOrderSound()
        } else if n > 0, OrderAlertPrefs.repeatRing,
                  UIApplication.shared.applicationState == .active,
                  Date() >= quietUntil,
                  Date().timeIntervalSince(lastRingAt) >= Self.repeatInterval {
            // Повторный сигнал, пока есть непринятые (как у Яндекс Еды для партнёров):
            // один звонок легко пропустить на шумной кухне.
            playNewOrderSound()
        }
    }

    /// Push «новый заказ» пришёл, когда приложение открыто. Сначала tick(); не
    /// прозвенел он — звоним сами, если заказ в другой точке владельца или этот
    /// заказ ещё не звенел. Раньше вместо номера было окно «минута с прошлого
    /// звонка»: заказ B через 30 с после принятого на кассе A приходил тихой плашкой.
    /// Старый сервер без last_new_id или push без order_id — прежнее окно 60 с
    /// (push сотрудникам идёт через очередь с опозданием до минуты).
    func announcePushedOrder(shopId: Int?, orderId: Int? = nil) async {
        guard Session.shared.isLoggedIn else { return }
        pushArrivals += 1
        let before = lastRingAt
        await tick()
        guard lastRingAt == before, Session.shared.isLoggedIn else { return }   // tick уже прозвенел
        let otherShop = shopId != nil && shopId != Session.shared.activeShopId
        guard otherShop || Session.shared.can("orders") else { return }
        if !otherShop {
            if serverHasLastNewId, let oid = orderId, oid > 0 {
                guard oid > lastRungNewId else { return }   // по этому (или более свежему) уже звенели
                // Опрос только что прошёл: заказа среди новых уже нет (приняли на
                // кассе или отменили) — звонить не о чем.
                if lastTickOK && oid > serverLastNewId { return }
                lastRungNewId = oid
            } else {
                guard Date().timeIntervalSince(lastRingAt) > 60 else { return }
            }
        }
        if PushManager.shared.isEnabled(.newOrder) { playNewOrderSound() }
    }

    /// Выход из аккаунта: таймер стоп, счётчик и бейдж иконки в ноль. Раньше
    /// бейдж с числом заказов прежнего магазина оставался после выхода.
    func resetAfterLogout() {
        epoch += 1
        stop()
        newCount = 0
        lastAnnounced = 0
        lastRungNewId = 0
        serverLastNewId = 0
        lastTickOK = false
        failStreak = 0
        lastOkAt = nil
        connectionLost = false
        Self.setAppBadge(0)
    }

    /// Бейдж иконки. setBadgeCount — под проверкой версии (так сборка Codemagic уже проходила);
    /// на iOS 16 — старым свойством.
    private static func setAppBadge(_ n: Int) {
        if #available(iOS 17.0, *) {
            UNUserNotificationCenter.current().setBadgeCount(n) { _ in }
        } else {
            UIApplication.shared.applicationIconBadgeNumber = n
        }
    }

    /// Сообщить поллеру, что заказы просмотрены (после захода в список) — звук не повторяется,
    /// но бейдж остаётся, пока сервер отдаёт новые заказы.
    func acknowledge() { lastAnnounced = newCount }

    /// Смена магазина: счётчик прежнего не держим на вкладке, заказы нового не «звенят».
    func shopChanged() {
        epoch += 1; newCount = 0; lastAnnounced = 0; baselineNext = true
        // Номера заказов другого магазина — своя точка отсчёта (первый ответ).
        lastRungNewId = 0; serverLastNewId = 0; lastTickOK = false
        quietUntil = Date().addingTimeInterval(Self.repeatInterval)
        Task { await tick() }
    }

    func playNewOrderSound() {
        lastRingAt = Date()
        AudioServicesPlaySystemSound(1007)   // системный «трезвон» + вибрация ниже
        AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
    }
}
