import Foundation

// ============================================================================
//  Круг Н (П-103): «Сообщения покупателей» — сторона заведения.
//  Конверт seller-API {ok,data,error,errors,code}. Права — «Заказы»;
//  настройка — «Настройки». Старый сервер (404/405) — раздел скрываем молча.
// ============================================================================

extension API {

    /// status: "" (все) | "unread" | "blocked".
    func shopChatThreads(status: String, page: Int, perPage: Int = 30) async throws -> ShopChatThreadsPage {
        var q: [String: String] = ["page": String(Swift.max(1, page)), "per_page": String(perPage)]
        if !status.isEmpty { q["status"] = status }
        return try await getDetailed("api/seller/shop-threads", query: q, as: ShopChatThreadsPage.self)
    }

    /// Без afterId/beforeId — последние `limit`; afterId — новые; всегда по возрастанию id.
    func shopChatMessages(threadId: Int, afterId: Int? = nil, beforeId: Int? = nil,
                          limit: Int = 50) async throws -> ShopChatMessagesPage {
        var q: [String: String] = ["limit": String(limit)]
        if let a = afterId, a > 0 { q["after_id"] = String(a) }
        if let b = beforeId, b > 0 { q["before_id"] = String(b) }
        return try await getDetailed("api/seller/shop-threads/\(threadId)/messages", query: q,
                                     as: ShopChatMessagesPage.self)
    }

    /// clientId — ключ повтора на содержимое: тот же текст после обрыва уходит с тем же
    /// client_id, и сервер отдаёт уже созданное сообщение (created = false).
    func sendShopChatMessage(threadId: Int, text: String, clientId: String) async throws -> ShopChatSendResult {
        try await postDetailed("api/seller/shop-threads/\(threadId)/messages",
                               body: ["text": text, "client_id": clientId], as: ShopChatSendResult.self)
    }

    func markShopChatRead(threadId: Int) async throws {
        _ = try await post("api/seller/shop-threads/\(threadId)/read", as: ShopChatAck.self)
    }

    func blockShopChat(threadId: Int, on: Bool) async throws -> ShopChatBlockResult {
        try await post("api/seller/shop-threads/\(threadId)/block", body: ["on": on], as: ShopChatBlockResult.self)
    }

    /// reason: spam | fraud | abuse | other.
    func reportShopChat(threadId: Int, reason: String) async throws {
        _ = try await post("api/seller/shop-threads/\(threadId)/report", body: ["reason": reason],
                           as: ShopChatAck.self)
    }

    /// Счётчик для значка раздела: GET /api/seller/live → shop_chat (null — раздела нет).
    func sellerLiveShopChat() async throws -> Int? {
        let r = try await getDetailed("api/seller/live", as: SellerLiveShopChat.self, retries: 0)
        return r.shopChat
    }

    func buyerMessagesSetting() async throws -> BuyerMessagesSetting {
        try await getDetailed("api/seller/settings/buyer-messages", as: BuyerMessagesSetting.self)
    }

    func saveBuyerMessagesSetting(enabled: Bool) async throws -> BuyerMessagesSetting {
        try await post("api/seller/settings/buyer-messages", body: ["enabled": enabled],
                       as: BuyerMessagesSetting.self)
    }
}
