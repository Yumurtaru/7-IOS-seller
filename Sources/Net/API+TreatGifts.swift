import Foundation

// ============================================================================
//  «Подари кофе» / «Подвешенный хлеб» — кабинет продавца (routes/gifts.php).
// ============================================================================

extension API {

    func treatGiftSettings() async throws -> TreatGiftSettings {
        try await get("api/seller/gifts/settings", as: TreatGiftSettings.self)
    }

    /// Сохраняет всё сразу, как веб-кабинет. Чужие товары сервер молча отбрасывает.
    func saveTreatGiftSettings(accept: Bool, giftDays: Int, hangDays: Int,
                               hangProductIds: [Int]) async throws -> TreatGiftSettings {
        let body: [String: Any?] = [
            "accept": accept, "gift_days": giftDays, "hang_days": hangDays,
            "hang_product_ids": hangProductIds,
        ]
        return try await put("api/seller/gifts/settings", body: body, as: TreatGiftSettings.self)
    }

    /// Поиск товара для «Подвесить» (до 20 штук).
    func treatGiftProducts(query: String) async throws -> [TreatGiftProduct] {
        try await get("api/seller/gifts/products", query: ["q": query], as: [TreatGiftProduct].self)
    }

    /// Отчёт по 50 строк. kind: gift | hang; status: active | used | expired | refunded;
    /// from/to — yyyy-MM-dd по дате продажи (часы сервера).
    func treatGiftReport(kind: String?, status: String?, from: String?, to: String?,
                         page: Int) async throws -> TreatGiftReport {
        var q: [String: String] = ["page": String(page)]
        if let kind, !kind.isEmpty { q["kind"] = kind }
        if let status, !status.isEmpty { q["status"] = status }
        if let from, !from.isEmpty { q["from"] = from }
        if let to, !to.isEmpty { q["to"] = to }
        return try await get("api/seller/gifts/report", query: q, as: TreatGiftReport.self)
    }
}
