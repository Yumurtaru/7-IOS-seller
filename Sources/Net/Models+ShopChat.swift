import Foundation

// ============================================================================
//  Круг Н (П-103): «Сообщения покупателей» — переписка покупателей с заведением
//  до заказа, сторона заведения (routes/shop_chat.php, /api/seller/shop-threads).
//  Продавец декодирует БЕЗ convertFromSnakeCase — явные CodingKeys.
//  Все модели терпимы: нет поля / число строкой / null — не роняют экран.
// ============================================================================

/// Последнее сообщение диалога в списке.
struct ShopChatLast: Decodable, Hashable {
    let id: Int
    let text: String
    /// true — написало заведение (кто-то из сотрудников).
    let mine: Bool
    let createdAt: String?

    enum CodingKeys: String, CodingKey {
        case id, text, mine
        case createdAt = "created_at"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try c.decode(LenientInt.self, forKey: .id)).wrappedValue ?? 0
        text = ((try? c.decodeIfPresent(String.self, forKey: .text)) ?? nil) ?? ""
        mine = (try c.decode(LenientBool.self, forKey: .mine)).wrappedValue ?? false
        createdAt = (try? c.decodeIfPresent(String.self, forKey: .createdAt)) ?? nil
    }
}

/// Диалог (заведение + покупатель). Для продавца peer.name — «Анна К.».
struct ShopChatThread: Decodable, Identifiable, Hashable {
    let id: Int
    var peerName: String
    var last: ShopChatLast?
    var lastMessageAt: String?
    var unread: Int
    var canWrite: Bool
    var closed: Bool
    /// shop_unavailable | shop_chat_off | user_unavailable | blocked_by_me | blocked | nil.
    var closedReason: String?
    var blockedByMe: Bool
    let createdAt: String?

    enum CodingKeys: String, CodingKey {
        case id, peer, unread, closed
        case last = "last_message"
        case lastMessageAt = "last_message_at"
        case canWrite = "can_write"
        case closedReason = "closed_reason"
        case blockedByMe = "blocked_by_me"
        case createdAt = "created_at"
    }

    private struct Peer: Decodable {
        let name: String?
        enum CodingKeys: String, CodingKey { case name }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? nil
        }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try c.decode(LenientInt.self, forKey: .id)).wrappedValue ?? 0
        let peer = (try? c.decodeIfPresent(Peer.self, forKey: .peer)) ?? nil
        peerName = peer?.name ?? ""
        last = (try? c.decodeIfPresent(ShopChatLast.self, forKey: .last)) ?? nil
        lastMessageAt = (try? c.decodeIfPresent(String.self, forKey: .lastMessageAt)) ?? nil
        unread = (try c.decode(LenientInt.self, forKey: .unread)).wrappedValue ?? 0
        let cw = (try c.decode(LenientBool.self, forKey: .canWrite)).wrappedValue
        canWrite = cw ?? true
        closed = (try c.decode(LenientBool.self, forKey: .closed)).wrappedValue ?? false
        closedReason = (try? c.decodeIfPresent(String.self, forKey: .closedReason)) ?? nil
        blockedByMe = (try c.decode(LenientBool.self, forKey: .blockedByMe)).wrappedValue ?? false
        createdAt = (try? c.decodeIfPresent(String.self, forKey: .createdAt)) ?? nil
    }

    /// Имя в списке: сервер всегда шлёт, но пустое не показываем пустой строкой.
    var displayName: String { peerName.isEmpty ? "Покупатель" : peerName }

    /// Подпись причины, по которой писать нельзя; nil — писать можно.
    var closedText: String? {
        if canWrite { return nil }
        switch closedReason ?? "" {
        case "user_unavailable": return "Покупатель недоступен"
        case "blocked_by_me": return "Вы заблокировали покупателя"
        case "blocked": return "Покупатель ограничил переписку"
        case "shop_chat_off": return "Приём сообщений от покупателей выключен"
        case "shop_unavailable": return "Заведение недоступно"
        default: return "Переписка недоступна"
        }
    }
}

/// Сообщение переписки. У своих (from == "shop") sender_name — имя сотрудника.
struct ShopChatMessage: Decodable, Identifiable, Hashable {
    let id: Int
    let threadId: Int
    let mine: Bool
    let from: String
    let senderName: String?
    let text: String
    let clientId: String?
    let read: Bool
    let createdAt: String?

    enum CodingKeys: String, CodingKey {
        case id, mine, from, text, read
        case threadId = "thread_id"
        case senderName = "sender_name"
        case clientId = "client_id"
        case createdAt = "created_at"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try c.decode(LenientInt.self, forKey: .id)).wrappedValue ?? 0
        threadId = (try c.decode(LenientInt.self, forKey: .threadId)).wrappedValue ?? 0
        mine = (try c.decode(LenientBool.self, forKey: .mine)).wrappedValue ?? false
        from = ((try? c.decodeIfPresent(String.self, forKey: .from)) ?? nil) ?? (mine ? "shop" : "buyer")
        senderName = (try? c.decodeIfPresent(String.self, forKey: .senderName)) ?? nil
        text = ((try? c.decodeIfPresent(String.self, forKey: .text)) ?? nil) ?? ""
        clientId = (try? c.decodeIfPresent(String.self, forKey: .clientId)) ?? nil
        read = (try c.decode(LenientBool.self, forKey: .read)).wrappedValue ?? false
        createdAt = (try? c.decodeIfPresent(String.self, forKey: .createdAt)) ?? nil
    }
}

/// GET /api/seller/shop-threads → {items, total, page, per_page, pages, unread_total}.
struct ShopChatThreadsPage: Decodable {
    let items: [ShopChatThread]
    let total: Int
    let page: Int
    let pages: Int
    let unreadTotal: Int?

    enum CodingKeys: String, CodingKey {
        case items, total, page, pages
        case unreadTotal = "unread_total"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let raw = ((try? c.decodeIfPresent([ShopChatThread].self, forKey: .items)) ?? nil) ?? []
        items = raw.filter { $0.id > 0 }
        total = (try c.decode(LenientInt.self, forKey: .total)).wrappedValue ?? items.count
        page = (try c.decode(LenientInt.self, forKey: .page)).wrappedValue ?? 1
        pages = (try c.decode(LenientInt.self, forKey: .pages)).wrappedValue ?? 1
        unreadTotal = (try c.decode(LenientInt.self, forKey: .unreadTotal)).wrappedValue
    }
}

/// GET …/{id}/messages → {thread, items, has_more}.
struct ShopChatMessagesPage: Decodable {
    let thread: ShopChatThread?
    let items: [ShopChatMessage]
    let hasMore: Bool

    enum CodingKeys: String, CodingKey {
        case thread, items
        case hasMore = "has_more"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        thread = (try? c.decodeIfPresent(ShopChatThread.self, forKey: .thread)) ?? nil
        let raw = ((try? c.decodeIfPresent([ShopChatMessage].self, forKey: .items)) ?? nil) ?? []
        items = raw.filter { $0.id > 0 }
        hasMore = (try c.decode(LenientBool.self, forKey: .hasMore)).wrappedValue ?? false
    }
}

/// POST …/{id}/messages → {message, thread, created}.
struct ShopChatSendResult: Decodable {
    let message: ShopChatMessage?
    let thread: ShopChatThread?
    let created: Bool

    enum CodingKeys: String, CodingKey { case message, thread, created }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        message = (try? c.decodeIfPresent(ShopChatMessage.self, forKey: .message)) ?? nil
        thread = (try? c.decodeIfPresent(ShopChatThread.self, forKey: .thread)) ?? nil
        created = (try c.decode(LenientBool.self, forKey: .created)).wrappedValue ?? true
    }
}

/// POST …/{id}/block → {blocked_by_me, can_write}.
struct ShopChatBlockResult: Decodable {
    let blockedByMe: Bool?
    let canWrite: Bool?

    enum CodingKeys: String, CodingKey {
        case blockedByMe = "blocked_by_me"
        case canWrite = "can_write"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        blockedByMe = (try c.decode(LenientBool.self, forKey: .blockedByMe)).wrappedValue
        canWrite = (try c.decode(LenientBool.self, forKey: .canWrite)).wrappedValue
    }
}

/// Ответ без нужных полей (/read, /report): важен сам успех запроса.
struct ShopChatAck: Decodable {
    init(from decoder: Decoder) throws {}
}

/// GET|POST /api/seller/settings/buyer-messages → {enabled, module_on}.
struct BuyerMessagesSetting: Decodable {
    let enabled: Bool
    /// false — модуль выключен админкой площадки.
    let moduleOn: Bool

    enum CodingKeys: String, CodingKey {
        case enabled
        case moduleOn = "module_on"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = (try c.decode(LenientBool.self, forKey: .enabled)).wrappedValue ?? true
        moduleOn = (try c.decode(LenientBool.self, forKey: .moduleOn)).wrappedValue ?? true
    }
}

/// GET /api/seller/live — берём только shop_chat (int | null).
struct SellerLiveShopChat: Decodable {
    let shopChat: Int?

    enum CodingKeys: String, CodingKey { case shopChat = "shop_chat" }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        shopChat = (try c.decode(LenientInt.self, forKey: .shopChat)).wrappedValue
    }
}
