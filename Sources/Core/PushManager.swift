import Foundation
import Combine
import UIKit
import UserNotifications

/// Регистрация APNs-токена на бэкенде и настройки категорий уведомлений.
/// Сервер: POST /api/v1/push/register → Push::registerToken(user_id, token, 'ios_seller').
/// Платформа именно 'ios_seller': ключ .p8 на сервере общий для всей команды, а
/// apns-topic обязан совпадать с bundle id приложения (ru.marketplace.business).
/// Типы data.type, которые реально шлёт сервер продавцу:
///   new_order (Notify::sellerNewOrder), order_chat (сообщение клиента), campaign, support.
final class PushManager: ObservableObject {
    static let shared = PushManager()

    /// Сырой device-токен APNs в hex (64 символа), его ждёт core/Push.php::apns.
    @Published private(set) var deviceToken: String?

    /// Круг Г: идущая отвязка токена после выхода (одна за раз). Вход ждёт её конца перед регистрацией,
    /// иначе поздний unregister выключил бы токен новому входу. Трогают только с главного потока.
    var pendingUnbindTask: Task<Void, Never>?

    /// Текст ошибки, из-за которой push не работает. Раньше все три возможные
    /// причины (Apple не выдал токен, сервер не принял токен, отправка не дошла)
    /// молча проглатывались, и снаружи это выглядело одинаково — «не приходит».
    @Published private(set) var lastError: String?

    /// Токен принят сервером (POST /api/v1/push/register вернул success).
    @Published private(set) var serverRegistered = false

    func setDeviceToken(_ token: String) {
        // Колбэк APNs приходит на главном потоке — ставим токен сразу. Раньше
        // через async: следующий за ним registerIfPossible() успевал прочитать
        // nil и не отправлял новый токен (после переустановки — push не шли).
        if Thread.isMainThread {
            deviceToken = token
            lastError = nil
        } else {
            DispatchQueue.main.async {
                self.deviceToken = token
                self.lastError = nil
            }
        }
    }

    /// Apple отказалась выдать токен. Самая частая причина — у идентификатора
    /// приложения не включена возможность Push Notifications либо профиль
    /// подписи выпущен до её включения; тогда в тексте будет aps-environment.
    func reportAPNsFailure(_ error: Error) {
        let text = error.localizedDescription
        DispatchQueue.main.async {
            self.deviceToken = nil
            self.serverRegistered = false
            self.lastError = text.contains("aps-environment")
                ? "Apple не выдала токен: у приложения нет права на push. Включите Push Notifications у идентификатора ru.marketplace.business и перевыпустите профиль App Store."
                : "Apple не выдала токен: " + text
        }
    }

    /// Разрешение на уведомления на уровне iOS. Пока оно .notDetermined,
    /// приложения нет в «Настройки → Уведомления» — система показывает там
    /// только те приложения, которые хотя бы раз запросили разрешение.
    @Published private(set) var authorizationStatus: UNAuthorizationStatus = .notDetermined

    /// Локальные тумблеры категорий (фильтрация показа в foreground).
    enum Category: String, CaseIterable {
        case newOrder = "new_order"
        case chat = "order_chat"
        case other = "other"

        var title: String {
            switch self {
            // Ключ прежний (настройка сохраняется), подпись шире — как на Android:
            // сюда же брони, отмены, возвраты, события доставки.
            case .newOrder: return "Заказы, записи и доставка"
            case .chat: return "Сообщения в чате"
            case .other: return "Прочие уведомления"
            }
        }
    }

    func isEnabled(_ c: Category) -> Bool {
        UserDefaults.standard.object(forKey: "push_" + c.rawValue) as? Bool ?? true
    }

    func setEnabled(_ c: Category, _ on: Bool) {
        // Тумблер читает UserDefaults (не @Published): без этого сигнала экран не
        // перерисовывался, и переключатель мог визуально вернуться назад.
        if Thread.isMainThread { objectWillChange.send() }
        UserDefaults.standard.set(on, forKey: "push_" + c.rawValue)
    }

    /// Паритет 1:1 с Android (push/Push.kt → category): важное по заказам — не в «Прочих».
    /// Раньше брони столов и жилья, отмены, возвраты, «Заказ не ушёл в кассу» и ответы
    /// поддержки шли в «Прочие» и при выключенных «Прочих» не всплывали на открытом приложении.
    /// kind == "approval" (бронь жилья ждёт решения, без type) — тоже заказы.
    func category(forType type: String?, kind: String? = nil) -> Category {
        if kind == "approval" { return .newOrder }
        switch type {
        case "new_order", "order_cancelled", "order_returned", "new_return", "return",
             "lodging_booking_new", "lodging_booking_cancelled", "lodging_long_request",
             "reservation", "pool_call":
            return .newOrder
        // «Заказ не ушёл в кассу» — сервер шлёт в канал заказов (core/Push.php).
        // А516: pos_cancel — «Отмените заказ в кассе» (отменён в Yumurta, а во внешней кассе остался).
        case "pos_failed", "pos_rejected", "pos_dropped", "pos_cancel":
            return .newOrder
        // П-94.3: покупатель ответил на замену товара (answer: accepted|rejected|expired) — заказ.
        case "order_substitution_answer":
            return .newOrder
        // Круг Н: shop_message (покупатель написал заведению) — тоже чат.
        case "order_chat", "support_message", "shop_message": return .chat
        default: return .other
        }
    }

    /// Разрешены ли уведомления системой прямо сейчас.
    var isSystemAllowed: Bool {
        authorizationStatus == .authorized
            || authorizationStatus == .provisional
            || authorizationStatus == .ephemeral
    }

    /// Спросить разрешение. Окно iOS показывает ОДИН раз за установку:
    /// если пользователь уже ответил, вызов просто ничего не показывает.
    func requestAuthorization() {
        AppDelegate.askPushAuth()
    }

    /// Перечитать реальный статус у системы (после возврата из «Настроек»).
    func refreshAuthorizationStatus() {
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            let status = settings.authorizationStatus
            DispatchQueue.main.async {
                self.authorizationStatus = status
                // Разрешение есть, а токена нет — просим APNs выдать его заново.
                if self.isSystemAllowed && self.deviceToken == nil {
                    UIApplication.shared.registerForRemoteNotifications()
                }
            }
        }
    }

    /// Открыть страницу приложения в «Настройках» iPhone — единственный путь,
    /// если разрешение однажды отклонили: повторно окно система не покажет.
    func openSystemSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url, options: [:], completionHandler: nil)
    }

    /// Отправить токен на бэкенд (только если вошли и токен получен).
    func registerIfPossible() async {
        guard Keychain.get(.accessToken) != nil, let token = deviceToken else { return }
        // А105: сведения об установке; новый id установки — только когда данные телефона
        // открыты (до первой разблокировки файл id не прочитать — InstallInfo.deviceId).
        let canCreate = await MainActor.run { UIApplication.shared.isProtectedDataAvailable }
        let install = InstallInfo.pushFields(canCreate: canCreate)
        do {
            try await API.shared.registerPushToken(token, install: install)
            await MainActor.run { self.serverRegistered = true; self.lastError = nil }
        } catch {
            let text = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            await MainActor.run {
                self.serverRegistered = false
                self.lastError = "Сервер не принял токен: " + text
            }
        }
    }

    /// Живая проверка всей цепочки: сервер сам отправляет уведомление на все
    /// токены этого пользователя и возвращает ответ Apple по каждому.
    func runSelfTest() async -> String {
        guard Keychain.get(.accessToken) != nil else { return "Сначала войдите в аккаунт." }
        await registerIfPossible()
        do {
            let d = try await API.shared.sendPushTest()
            var lines: [String] = []
            lines.append(d.apnsConfigured ? "Уведомления на сервере: настроены"
                                          : "Уведомления на сервере не настроены — напишите в поддержку")
            lines.append("Топик продавца: " + d.topicSeller)
            if d.tokens.isEmpty {
                lines.append("Токенов в базе: НЕТ — сервер не получил токен этого устройства.")
            } else {
                lines.append("Токены в базе:")
                for t in d.tokens {
                    // Полный токен устройства на экране не нужен: первые 8 знаков для сверки.
                    lines.append(" • " + t.platform + (t.active ? "" : " (отключён)") + " — " + String(t.token.prefix(8)) + "…")
                }
            }
            lines.append("Отправлено: \(d.sent)")
            for r in d.report {
                lines.append((r.ok ? "✓ " : "✗ ") + r.platform + " — " + r.detail)
            }
            return lines.joined(separator: "\n")
        } catch {
            let text = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            return "Проверка не выполнена.\n" + text
        }
    }
}


// ── Отложенная отвязка push-токена после выхода (круг Г) ─────────────────────
// Выход без сети (или приложение уснуло до ответа): токен оставался за прежним
// аккаунтом, и его уведомления (суммы заказов, тексты клиентов) система показывала
// на экране блокировки. Запоминаем токен и досылаем POST push/unregister (без входа)
// при каждом возврате в приложение, пока сервер не ответит 2xx/404. Вход сбрасывает.
// Как в приложении покупателя (Core/Push.swift).
extension PushManager {
    private static let pendingUnbindKey = "push_unbind_pending"

    /// Запомнить токен и сразу попробовать отвязать.
    /// send: false — отвязку уже ведёт другая цепочка (сессия истекла, Session.pushUnregister): только запоминаем.
    func markPendingUnbind(_ token: String?, send: Bool = true) {
        guard let t = token, !t.isEmpty else { return }
        UserDefaults.standard.set(t, forKey: Self.pendingUnbindKey)
        if send { retryPendingUnbind() }
    }

    /// Вошли — отвязка больше не нужна (токен снова принадлежит вошедшему).
    func clearPendingUnbind() {
        UserDefaults.standard.removeObject(forKey: Self.pendingUnbindKey)
    }

    /// Дослать отвязку, пока никто не вошёл. Одновременно идёт только один запрос.
    func retryPendingUnbind() {
        guard pendingUnbindTask == nil,
              Keychain.get(.accessToken) == nil,
              let t = UserDefaults.standard.string(forKey: Self.pendingUnbindKey), !t.isEmpty,
              let url = URL(string: API.base + "/api/v1/push/unregister"),
              let body = try? JSONSerialization.data(withJSONObject: ["token": t]) else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = body
        req.timeoutInterval = 15
        let key = Self.pendingUnbindKey
        pendingUnbindTask = Task { @MainActor [weak self] in
            // Отдельная сессия без cookie: чужих заголовков входа здесь быть не должно.
            let s = URLSession(configuration: .ephemeral)
            if let (_, resp) = try? await s.data(for: req) {
                // 2xx — отвязано; 404 — ручки нет на старом сервере, больше не повторяем.
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                if (200..<300).contains(code) || code == 404,
                   UserDefaults.standard.string(forKey: key) == t {
                    UserDefaults.standard.removeObject(forKey: key)
                }
            }
            s.finishTasksAndInvalidate()
            self?.pendingUnbindTask = nil
        }
    }
}
