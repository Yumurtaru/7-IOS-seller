import Foundation

// ============================================================================
//  «Честный ЗНАК» (routes/seller_marking.php, core/Crpt.php) — ответы, которые
//  читает телефон. Все поля толерантные: числа PHP бывают строками, строки
//  истории кег — сырые строки БД. Неизвестные поля игнорируются.
// ============================================================================

/// GET /api/seller/marking/state → {state, stats, can_manage, can_sign}.
struct MarkingStateResponse: Decodable {
    var state: MarkingConn?
    var stats: MarkingStats?
    @LenientBool var canManage: Bool?
    @LenientBool var canSign: Bool?

    enum CodingKeys: String, CodingKey {
        case state, stats
        case canManage = "can_manage"
        case canSign = "can_sign"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        state = try? c.decodeIfPresent(MarkingConn.self, forKey: .state)
        stats = try? c.decodeIfPresent(MarkingStats.self, forKey: .stats)
        _canManage = try c.decode(LenientBool.self, forKey: .canManage)
        _canSign = try c.decode(LenientBool.self, forKey: .canSign)
    }
}

/// Состояние входа в ГИС МТ (Crpt::state). Токена и подписи здесь нет.
struct MarkingConn: Decodable {
    @LenientBool var connected: Bool?
    @LenientString var expiresHm: String?
    @LenientBool var everConnected: Bool?
    @LenientBool var innOk: Bool?
    @LenientString var lastError: String?

    enum CodingKeys: String, CodingKey {
        case connected
        case expiresHm = "expires_hm"
        case everConnected = "ever_connected"
        case innOk = "inn_ok"
        case lastError = "last_error"
    }
}

/// Сводка (Crpt::stats). docs — {статус: число} (пустой — {}).
struct MarkingStats: Decodable {
    @LenientInt var inStock: Int?
    @LenientInt var overdue: Int?
    @LenientInt var dueSoon: Int?
    @LenientInt var expiring: Int?
    @LenientInt var problem: Int?
    @LenientInt var kegsOnTap: Int?
    @LenientInt var sold: Int?
    @LenientStringMap var docs: [String: String]

    enum CodingKeys: String, CodingKey {
        case overdue, expiring, problem, docs, sold
        case inStock = "in_stock"
        case dueSoon = "due_soon"
        case kegsOnTap = "kegs_on_tap"
    }

    /// Черновики, ждущие подписи УКЭП.
    var draftDocs: Int { Int(docs["draft"] ?? "") ?? 0 }
}

/// POST /api/seller/marking/check → {items, counts, connected, api_error, total}.
struct MarkingCheckResponse: Decodable {
    var items: [MarkingCheckItem]
    @LenientBool var connected: Bool?
    @LenientString var apiError: String?

    enum CodingKeys: String, CodingKey {
        case items, connected
        case apiError = "api_error"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = (try? c.decodeIfPresent([MarkingCheckItem].self, forKey: .items)) ?? []
        _connected = try c.decode(LenientBool.self, forKey: .connected)
        _apiError = try c.decode(LenientString.self, forKey: .apiError)
    }
}

/// Строка проверки кода (Crpt::resultFromRow; у «не кода» и «не удалось проверить» — только cis и вердикт).
struct MarkingCheckItem: Decodable, Identifiable {
    @LenientString var cisRaw: String?
    @LenientString var gtin: String?
    @LenientString var name: String?
    @LenientString var pgName: String?
    @LenientString var ownerName: String?
    @LenientBool var mine: Bool?
    @LenientString var expirationDate: String?
    @LenientString var verdictRaw: String?
    @LenientString var verdictText: String?
    @LenientString var verdictKind: String?
    @LenientBool var cached: Bool?

    enum CodingKeys: String, CodingKey {
        case gtin, name, mine, cached
        case cisRaw = "cis"
        case pgName = "pg_name"
        case ownerName = "owner_name"
        case expirationDate = "expiration_date"
        case verdictRaw = "verdict"
        case verdictText = "verdict_text"
        case verdictKind = "verdict_kind"
    }

    var cis: String { cisRaw ?? "" }
    var verdict: String { verdictRaw ?? "error" }
    var id: String { cis }

    /// Заголовок строки: название, иначе GTIN, иначе «Код».
    var title: String {
        if let n = name, !n.isEmpty { return n }
        if let g = gtin, !g.isEmpty { return "GTIN " + g }
        return "Код"
    }
}

/// GET /api/seller/marking/taps → {taps, unassigned, history}.
struct MarkingTapsResponse: Decodable {
    var taps: [MarkingTap]
    var unassigned: [MarkingKeg]
    var history: [MarkingKegHistory]

    enum CodingKeys: String, CodingKey { case taps, unassigned, history }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        taps = (try? c.decodeIfPresent([MarkingTap].self, forKey: .taps)) ?? []
        unassigned = (try? c.decodeIfPresent([MarkingKeg].self, forKey: .unassigned)) ?? []
        history = (try? c.decodeIfPresent([MarkingKegHistory].self, forKey: .history)) ?? []
    }
}

struct MarkingTap: Decodable, Identifiable {
    @LenientInt var tapId: Int?
    @LenientString var name: String?
    var kegs: [MarkingKeg]

    enum CodingKeys: String, CodingKey {
        case name, kegs
        case tapId = "id"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        _tapId = try c.decode(LenientInt.self, forKey: .tapId)
        _name = try c.decode(LenientString.self, forKey: .name)
        kegs = (try? c.decodeIfPresent([MarkingKeg].self, forKey: .kegs)) ?? []
    }

    var id: Int { tapId ?? 0 }
    var title: String { (name ?? "").isEmpty ? "Кран" : (name ?? "") }
}

/// Кега на кране (planned — подключение ещё не подтверждено ЧЗ, connected — подтверждено).
/// Литры — строки «0.000» (CrptPos::kegVolumes), volume_l = null — номинал не указан.
struct MarkingKeg: Decodable, Identifiable {
    @LenientInt var kegId: Int?
    @LenientString var cis: String?
    @LenientString var cisTail: String?
    @LenientString var productName: String?
    @LenientString var connectDate: String?
    @LenientString var expiresOn: String?
    @LenientInt var daysLeft: Int?
    @LenientString var state: String?
    @LenientInt var docId: Int?
    @LenientString var docStatus: String?
    @LenientString var docStatusLabel: String?
    @LenientString var docError: String?
    @LenientString var confirmBy: String?
    @LenientString var confirmState: String?
    @LenientString var soldL: String?
    @LenientString var volumeL: String?
    @LenientString var leftL: String?

    enum CodingKeys: String, CodingKey {
        case cis, state
        case kegId = "id"
        case cisTail = "cis_tail"
        case productName = "product_name"
        case connectDate = "connect_date"
        case expiresOn = "expires_on"
        case daysLeft = "days_left"
        case docId = "doc_id"
        case docStatus = "doc_status"
        case docStatusLabel = "doc_status_label"
        case docError = "doc_error"
        case confirmBy = "confirm_by"
        case confirmState = "confirm_state"
        case soldL = "sold_l"
        case volumeL = "volume_l"
        case leftL = "left_l"
    }

    var id: Int { kegId ?? 0 }
    var title: String { (productName ?? "").isEmpty ? "Кега" : (productName ?? "") }
    var tail: String {
        if let t = cisTail, !t.isEmpty { return t }
        return "…" + String((cis ?? "").suffix(8))
    }
    var isConnected: Bool { state == "connected" }
    var isPlanned: Bool { state == "planned" }
}

/// История кег (сырые строки БД: числа могут прийти строками).
struct MarkingKegHistory: Decodable, Identifiable {
    @LenientInt var rowId: Int?
    @LenientString var cis: String?
    @LenientString var productName: String?
    @LenientString var connectDate: String?
    @LenientString var state: String?
    @LenientString var tapName: String?

    enum CodingKeys: String, CodingKey {
        case cis, state
        case rowId = "id"
        case productName = "product_name"
        case connectDate = "connect_date"
        case tapName = "tap_name"
    }

    var id: Int { rowId ?? 0 }
}

/// POST/PUT /api/seller/marking/taps → {id, name}.
struct MarkingTapSaveAck: Decodable {
    @LenientInt var id: Int?
    @LenientString var name: String?
}

/// Ответы «снять кегу» ({finished:true}) и «убрать кран» ({deleted:true}) — поля не нужны.
struct MarkingFlagAck: Decodable {
    init(from decoder: Decoder) throws {}
}

/// POST /api/seller/marking/documents (kind=tap) → {doc, existing, skipped}.
struct MarkingDraftResponse: Decodable {
    var doc: MarkingDocShort?
    @LenientBool var existing: Bool?
    var skipped: [MarkingSkipped]

    enum CodingKeys: String, CodingKey { case doc, existing, skipped }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        doc = try? c.decodeIfPresent(MarkingDocShort.self, forKey: .doc)
        _existing = try c.decode(LenientBool.self, forKey: .existing)
        skipped = (try? c.decodeIfPresent([MarkingSkipped].self, forKey: .skipped)) ?? []
    }
}

/// Документ ЧЗ — только то, что показывает телефон (Crpt::docRow; body/items не читаем).
struct MarkingDocShort: Decodable, Identifiable {
    @LenientInt var docId: Int?
    @LenientString var typeLabel: String?
    @LenientString var status: String?
    @LenientString var statusLabel: String?
    @LenientString var statusKind: String?
    @LenientString var dueDate: String?
    @LenientString var dueState: String?
    @LenientString var summary: String?
    @LenientString var errorText: String?

    enum CodingKeys: String, CodingKey {
        case status, summary
        case docId = "id"
        case typeLabel = "type_label"
        case statusLabel = "status_label"
        case statusKind = "status_kind"
        case dueDate = "due_date"
        case dueState = "due_state"
        case errorText = "error_text"
    }

    var id: Int { docId ?? 0 }
}

/// GET /api/seller/marking/documents?group= → {items, total, page, per_page}.
struct MarkingDocsPage: Decodable {
    var items: [MarkingDocShort]
    @LenientInt var total: Int?
    @LenientInt var page: Int?
    @LenientInt var perPage: Int?

    enum CodingKeys: String, CodingKey {
        case items, total, page
        case perPage = "per_page"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = (try? c.decodeIfPresent([MarkingDocShort].self, forKey: .items)) ?? []
        _total = try c.decode(LenientInt.self, forKey: .total)
        _page = try c.decode(LenientInt.self, forKey: .page)
        _perPage = try c.decode(LenientInt.self, forKey: .perPage)
    }
}

/// POST /api/seller/marking/documents/{id}/refresh → {doc}.
struct MarkingDocRefresh: Decodable {
    var doc: MarkingDocShort?
}

struct MarkingSkipped: Decodable {
    @LenientString var cis: String?
    @LenientString var reason: String?
}
