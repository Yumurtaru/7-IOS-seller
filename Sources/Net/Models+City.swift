import Foundation

// ============================================================================
//  Models+City.swift — «Лента города» от имени заведения (волна А5453).
//  Сервер: routes/seller_feed.php, сериализаторы core/CityFeed.php (authorOut,
//  photoOut, postsOut, pollsFor, commentsOut). Конверт кабинета {ok, data, error}.
//  Продавец декодирует БЕЗ convertFromSnakeCase — все ключи заданы явно.
//  Все поля необязательные: старый сервер/новое поле приложение не роняет.
// ============================================================================

struct CityAuthor: Decodable {
    var type: String?               // user | shop | city
    @LenientInt var authorId: Int?
    var name: String?
    var avatarUrl: String?
    var shopSlug: String?
    @LenientBool var isMe: Bool?
    var badge: String?

    enum CodingKeys: String, CodingKey {
        case type, name, badge
        case authorId = "id"
        case avatarUrl = "avatar_url"
        case shopSlug = "shop_slug"
        case isMe = "is_me"
    }
}

struct CityPhoto: Decodable, Identifiable {
    @LenientInt var photoId: Int?
    var thumb: String?
    var card: String?
    var full: String?

    enum CodingKeys: String, CodingKey {
        case thumb, card, full
        case photoId = "id"
    }
    var id: Int { photoId ?? 0 }
}

struct CityPollOption: Decodable, Identifiable {
    @LenientInt var optionId: Int?
    var text: String?
    @LenientInt var votes: Int?
    @LenientInt var percent: Int?

    enum CodingKeys: String, CodingKey {
        case text, votes, percent
        case optionId = "id"
    }
    var id: Int { optionId ?? 0 }
}

struct CityPoll: Decodable {
    var question: String?
    var options: [CityPollOption]?
    @LenientInt var totalVotes: Int?
    @LenientInt var myVote: Int?
    var closesAt: String?
    @LenientBool var closed: Bool?
    @LenientBool var resultsVisible: Bool?

    enum CodingKeys: String, CodingKey {
        case question, options, closed
        case totalVotes = "total_votes"
        case myVote = "my_vote"
        case closesAt = "closes_at"
        case resultsVisible = "results_visible"
    }
}

struct CityPost: Decodable, Identifiable {
    @LenientInt var postId: Int?
    @LenientInt var cityId: Int?
    var author: CityAuthor?
    var topic: String?
    var topicLabel: String?
    var text: String?
    var photos: [CityPhoto]?
    var createdAt: String?
    var editedAt: String?
    @LenientInt var likesCount: Int?
    @LenientInt var commentsCount: Int?
    var status: String?             // published | pending | rejected | hidden
    var rejectReason: String?
    @LenientBool var canEdit: Bool?
    @LenientBool var canDelete: Bool?
    var shareUrl: String?
    @LenientBool var pinned: Bool?
    var poll: CityPoll?

    enum CodingKeys: String, CodingKey {
        case author, topic, text, photos, status, pinned, poll
        case postId = "id"
        case cityId = "city_id"
        case topicLabel = "topic_label"
        case createdAt = "created_at"
        case editedAt = "edited_at"
        case likesCount = "likes_count"
        case commentsCount = "comments_count"
        case rejectReason = "reject_reason"
        case canEdit = "can_edit"
        case canDelete = "can_delete"
        case shareUrl = "share_url"
    }
    var id: Int { postId ?? 0 }
}

struct CityComment: Decodable, Identifiable {
    @LenientInt var commentId: Int?
    @LenientInt var postId: Int?
    @LenientInt var parentId: Int?
    var author: CityAuthor?
    var text: String?
    var createdAt: String?
    var status: String?
    @LenientBool var canDelete: Bool?
    @LenientInt var repliesCount: Int?

    enum CodingKeys: String, CodingKey {
        case author, text, status
        case commentId = "id"
        case postId = "post_id"
        case parentId = "parent_id"
        case createdAt = "created_at"
        case canDelete = "can_delete"
        case repliesCount = "replies_count"
    }
    var id: Int { commentId ?? 0 }
}

struct CityPostsPage: Decodable {
    var items: [CityPost]?
    var nextCursor: String?
    enum CodingKeys: String, CodingKey {
        case items
        case nextCursor = "next_cursor"
    }
}

struct CityCommentsPage: Decodable {
    var items: [CityComment]?
    var nextCursor: String?
    enum CodingKeys: String, CodingKey {
        case items
        case nextCursor = "next_cursor"
    }
}

struct CityPostBox: Decodable { var post: CityPost? }
struct CityCommentBox: Decodable { var comment: CityComment? }
struct CityPhotoBox: Decodable { var photo: CityPhoto? }

struct CityTopic: Decodable, Identifiable {
    var code: String?
    var label: String?
    var id: String { code ?? "" }
}

struct CityRules: Decodable {
    @LenientInt var version: Int?
    var title: String?
    var text: String?
}

/// GET /api/seller/feed/stats.
struct CityStats: Decodable {
    @LenientBool var enabled: Bool?
    @LenientInt var followersCount: Int?
    @LenientInt var postsPublished: Int?
    @LenientInt var postsPending: Int?
    @LenientInt var postsRejected: Int?
    @LenientInt var postsHidden: Int?
    @LenientInt var rulesVersion: Int?
    @LenientBool var rulesAccepted: Bool?
    @LenientBool var canPost: Bool?
    var cannotPostReason: String?
    var topics: [CityTopic]?
    var rules: CityRules?

    enum CodingKeys: String, CodingKey {
        case enabled, topics, rules
        case followersCount = "followers_count"
        case postsPublished = "posts_published"
        case postsPending = "posts_pending"
        case postsRejected = "posts_rejected"
        case postsHidden = "posts_hidden"
        case rulesVersion = "rules_version"
        case rulesAccepted = "rules_accepted"
        case canPost = "can_post"
        case cannotPostReason = "cannot_post_reason"
    }
}

// ── Метка брони «Найти в городе» у заказа ──────────────────────────────────
enum ReserveLabel {
    /// reserve_until — "yyyy-MM-dd HH:mm:ss" по часам города заведения (или ISO с «T»).
    /// Берём «HH:mm» из строки как есть, без перевода поясов. Нет брони/пусто — nil.
    static func text(until: String?, code: String?) -> String? {
        guard let raw = until?.trimmingCharacters(in: .whitespacesAndNewlines), raw.count >= 16 else { return nil }
        if raw.hasPrefix("0000") { return nil }
        let normalized = raw.replacingOccurrences(of: "T", with: " ")
        let parts = normalized.split(separator: " ")
        guard parts.count >= 2 else { return nil }
        let hm = String(parts[1].prefix(5))
        guard hm.count == 5 else { return nil }
        var out = "Бронь до " + hm
        if let c = code?.trimmingCharacters(in: .whitespacesAndNewlines), !c.isEmpty {
            out += " · код " + c
        }
        return out
    }
}

extension OrderDetail {
    /// «Бронь до 16:40 · код 4821» или nil, если заказ не бронь.
    var reserveLabel: String? { ReserveLabel.text(until: reserveUntil, code: reserveCode) }
}

/// GET|PUT /api/seller/city-find — настройка брони «Найти в городе» (А5454).
struct CityFindSettings: Decodable {
    @LenientBool var allowReserve: Bool?
    @LenientInt var reserveHours: Int?
    @LenientBool var featureEnabled: Bool?

    enum CodingKeys: String, CodingKey {
        case allowReserve = "allow_reserve"
        case reserveHours = "reserve_hours"
        case featureEnabled = "feature_enabled"
    }
}
