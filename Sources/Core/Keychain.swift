import Foundation
import Security
import UIKit

/// Хранение токенов в Keychain (не в UserDefaults — требование безопасности кабинета).
enum Keychain {
    enum Key: String {
        case accessToken = "ru.marketplace.business.access_token"
        case refreshToken = "ru.marketplace.business.refresh_token"
    }

    @discardableResult
    static func set(_ value: String, for key: Key) -> Bool {
        guard let data = value.data(using: .utf8) else { return false }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: key.rawValue,
        ]
        SecItemDelete(query as CFDictionary)
        var attrs = query
        attrs[kSecValueData as String] = data
        // «Только на этом устройстве»: токены не переезжают на другой телефон
        // через резервную копию.
        attrs[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(attrs as CFDictionary, nil) == errSecSuccess
    }

    static func get(_ key: Key) -> String? {
        InstallMark.checkOnce()
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: key.rawValue,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func delete(_ key: Key) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: key.rawValue,
        ]
        SecItemDelete(query as CFDictionary)
    }

    static func clearAll() {
        delete(.accessToken)
        delete(.refreshToken)
    }
}

/// Первый запуск после установки. Keychain переживает удаление приложения (UserDefaults и Application Support — нет):
/// после переустановки открывался вход прежнего человека. Метки нет и нет признаков прежней версии
/// (ключи UserDefaults сессии, файл номера установки) — новая установка: токены стираются, ставится метка.
/// Есть признак — обновление: вход сохраняется, метка ставится.
/// Не на главном потоке и до первой разблокировки телефона (UserDefaults закрыт и выглядит пустым) — не проверяем:
/// иначе вошедшего стёрло бы по ошибке; проверка повторится при следующем чтении на главном потоке.
enum InstallMark {
    static let key = "seller.installed"
    /// Ключи UserDefaults прежних версий.
    static let priorKeys: Set<String> = ["seller_user", "seller_permissions", "seller_shop_type", "seller_role_name", "seller_staff_name"]
    private static var done = false

    /// true — новая установка: стереть Keychain.
    static func isFreshInstall(marked: Bool, defaultsKeys: [String], installFileExists: Bool) -> Bool {
        if marked || installFileExists { return false }
        return !defaultsKeys.contains { priorKeys.contains($0) }
    }

    /// Один раз за запуск (до первого чтения токенов).
    static func checkOnce() {
        guard !done, Thread.isMainThread else { return }
        guard UIApplication.shared.isProtectedDataAvailable else { return }
        done = true
        run(wipe: { Keychain.clearAll() })
    }

    static func run(defaults: UserDefaults = .standard, wipe: () -> Void) {
        if defaults.bool(forKey: key) { return }
        let fileExists = InstallInfo.fileURL.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        if isFreshInstall(marked: false, defaultsKeys: Array(defaults.dictionaryRepresentation().keys), installFileExists: fileExists) {
            wipe()
        }
        defaults.set(true, forKey: key)
    }
}
