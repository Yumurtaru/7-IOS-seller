import Foundation

/// Заголовки, по которым сервер узнаёт сборку: X-App-Version, X-Client, X-Platform.
/// Неизвестные заголовки сервер игнорирует — контракт не меняется.
enum ClientHeaders {
    /// «1.0.9 (42)»: версия и номер сборки; нет номера — только версия.
    static let appVersion: String = {
        let info = Bundle.main.infoDictionary
        let v = ((info?["CFBundleShortVersionString"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let b = ((info?["CFBundleVersion"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if v.isEmpty { return b.isEmpty ? "unknown" : b }
        return b.isEmpty ? v : "\(v) (\(b))"
    }()

    static let all: [String: String] = [
        "X-App-Version": appVersion,
        "X-Client": "seller",
        "X-Platform": "ios"
    ]

    /// Для запросов через URLSession.shared (у своих сессий заголовки заданы в конфигурации).
    static func apply(_ req: inout URLRequest) {
        for (k, v) in all { req.setValue(v, forHTTPHeaderField: k) }
    }
}
