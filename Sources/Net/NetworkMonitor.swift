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

    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self = self else { return }
            self.lock.lock()
            self.online = (path.status == .satisfied)
            self.lock.unlock()
        }
        monitor.start(queue: DispatchQueue(label: "network.monitor"))
    }
}
