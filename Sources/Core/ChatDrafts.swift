import Foundation

// Черновик сообщения в чате заказа: по точке и заказу, живёт сутки.
// Раньше «Готово» стирало набранное, но не отправленное сообщение.
// При выходе из аккаунта стирается целиком (Session.signOut).
enum ChatDrafts {
    private static let storeKey = "seller_chat_drafts"
    private static let ttl: TimeInterval = 24 * 60 * 60

    private static func key(shopId: Int?, orderId: Int) -> String {
        let shop = shopId ?? 0
        return "\(shop):\(orderId)"
    }

    private static func read() -> [String: [String: Any]] {
        return (UserDefaults.standard.dictionary(forKey: storeKey) as? [String: [String: Any]]) ?? [:]
    }

    static func load(shopId: Int?, orderId: Int) -> String {
        let all = read()
        guard let row = all[key(shopId: shopId, orderId: orderId)],
              let text = row["t"] as? String,
              let at = row["at"] as? Double,
              Date().timeIntervalSince1970 - at < ttl else { return "" }
        return text
    }

    /// Пустой текст — черновик удаляется. Заодно сметаем просроченные.
    static func save(_ text: String, shopId: Int?, orderId: Int) {
        var all = read()
        let now = Date().timeIntervalSince1970
        all = all.filter { entry in
            guard let at = entry.value["at"] as? Double else { return false }
            return now - at < ttl
        }
        let k = key(shopId: shopId, orderId: orderId)
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            all.removeValue(forKey: k)
        } else {
            all[k] = ["t": text, "at": now]
        }
        UserDefaults.standard.set(all, forKey: storeKey)
    }

    static func clearAll() {
        UserDefaults.standard.removeObject(forKey: storeKey)
    }
}
