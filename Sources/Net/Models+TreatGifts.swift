import Foundation

// ============================================================================
//  «Подари кофе» и «Подвешенный хлеб» — сторона продавца (сервер: routes/gifts.php,
//  core/Gifts.php, волна А5456). Продаются только на кассе; здесь — настройки и отчёт.
//
//  GET/PUT /api/seller/gifts/settings
//     → {accept, gift_days, hang_days, hang_products:[{id,name,price:"0.00"}], feature_enabled}
//     PUT ← {accept, gift_days (7–90), hang_days (30–180), hang_product_ids:[Int] (≤300)}
//  GET /api/seller/gifts/products?q=   → [{id,name,price:"0.00"}] (до 20)
//  GET /api/seller/gifts/report?kind=gift|hang&status=active|used|expired|refunded&from&to&page
//     → {summary:{…_qty, …_amount:"0.00", count}, items:[…], page, pages, total} (по 50)
//  Права: раздел «Клиенты» (customers); PUT — «Клиенты → бонусы» (customers.bonus).
//  Количество бывает дробным (весовой товар: num() отдаёт 1 или 1.5) — Decimal.
// ============================================================================

struct TreatGiftProduct: Decodable, Identifiable, Hashable {
    @LenientInt var productId: Int?
    let name: String?
    @LenientDecimal var price: Decimal?

    var id: Int { productId ?? 0 }

    enum CodingKeys: String, CodingKey {
        case name, price
        case productId = "id"
    }
}

struct TreatGiftSettings: Decodable {
    @LenientBool var accept: Bool?
    @LenientInt var giftDays: Int?
    @LenientInt var hangDays: Int?
    let hangProducts: [TreatGiftProduct]?
    @LenientBool var featureEnabled: Bool?

    enum CodingKeys: String, CodingKey {
        case accept
        case giftDays = "gift_days"
        case hangDays = "hang_days"
        case hangProducts = "hang_products"
        case featureEnabled = "feature_enabled"
    }
}

struct TreatGiftSummary: Decodable {
    @LenientInt var count: Int?
    @LenientDecimal var soldQty: Decimal?
    @LenientDecimal var soldAmount: Decimal?
    @LenientDecimal var redeemedQty: Decimal?
    @LenientDecimal var redeemedAmount: Decimal?
    @LenientDecimal var outstandingQty: Decimal?
    @LenientDecimal var outstandingAmount: Decimal?
    @LenientDecimal var expiredQty: Decimal?
    @LenientDecimal var expiredAmount: Decimal?
    @LenientDecimal var refundedQty: Decimal?
    @LenientDecimal var refundedAmount: Decimal?

    enum CodingKeys: String, CodingKey {
        case count
        case soldQty = "sold_qty"
        case soldAmount = "sold_amount"
        case redeemedQty = "redeemed_qty"
        case redeemedAmount = "redeemed_amount"
        case outstandingQty = "outstanding_qty"
        case outstandingAmount = "outstanding_amount"
        case expiredQty = "expired_qty"
        case expiredAmount = "expired_amount"
        case refundedQty = "refunded_qty"
        case refundedAmount = "refunded_amount"
    }
}

struct TreatGiftItem: Decodable, Identifiable {
    @LenientInt var giftId: Int?
    let kind: String?            // gift | hang
    let status: String?          // active | used | expired | refunded
    let productName: String?
    @LenientDecimal var qtyTotal: Decimal?
    @LenientDecimal var qtyLeft: Decimal?
    @LenientDecimal var unitAmount: Decimal?
    @LenientDecimal var total: Decimal?
    let recipientPhoneMasked: String?
    let giverName: String?
    let expiresAt: String?
    let createdAt: String?

    var id: Int { giftId ?? 0 }

    enum CodingKeys: String, CodingKey {
        case kind, status, total
        case giftId = "id"
        case productName = "product_name"
        case qtyTotal = "qty_total"
        case qtyLeft = "qty_left"
        case unitAmount = "unit_amount"
        case recipientPhoneMasked = "recipient_phone_masked"
        case giverName = "giver_name"
        case expiresAt = "expires_at"
        case createdAt = "created_at"
    }
}

struct TreatGiftReport: Decodable {
    let summary: TreatGiftSummary?
    let items: [TreatGiftItem]?
    @LenientInt var page: Int?
    @LenientInt var pages: Int?
    @LenientInt var total: Int?

    enum CodingKeys: String, CodingKey {
        case summary, items, page, pages, total
    }
}

/// Подписи типов и статусов — как в веб-кабинете (seller-settings.js, «Отчёт „Подарки“»).
enum TreatGiftLabels {
    static func kind(_ k: String?) -> String { k == "hang" ? "Подвешено" : "Подарок" }

    static func status(_ s: String?) -> String {
        switch s {
        case "active": return "Не выдан"
        case "used": return "Выдан"
        case "expired": return "Истёк"
        case "refunded": return "Возвращён"
        default: return s ?? "—"
        }
    }
}
