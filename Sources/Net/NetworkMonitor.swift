import Foundation
import Network

/// Следит за наличием сети (NWPathMonitor), чтобы без сети GET не ждал связь
/// до минуты (waitsForConnectivity) и не повторялся по таймауту.
/// До первого обновления пути считаем, что сеть есть: ложного «нет сети» на старте не бывает.
final class NetworkMonitor: @unchecked Sendable {
    static let shared = NetworkMonitor()
    private let monitor = NWPathMonitor()
    private let lock = NSLock()
    private var online = true

    /// Сети нет по последнему обновлению пути (потокобезопасно, можно читать откуда угодно).
    var isOffline: Bool {
        lock.lock(); defer { lock.unlock() }
        return !online
    }

    /// Сеть пропала или вернулась (рассылается на главном потоке, только при смене
    /// состояния). Его слушает NewOrderPoller: полоса «Нет связи» и опрос сразу при возврате.
    static let changedNotification = Notification.Name("yumurta.networkChanged")

    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self = self else { return }
            let now = (path.status == .satisfied)
            self.lock.lock()
            let changed = self.online != now
            self.online = now
            self.lock.unlock()
            if changed {
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: NetworkMonitor.changedNotification, object: nil)
                }
            }
        }
        monitor.start(queue: DispatchQueue(label: "network.monitor"))
    }
}
