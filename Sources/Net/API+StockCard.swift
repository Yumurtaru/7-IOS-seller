import Foundation

// ============================================================================
//  А5460 (routes/seller_product_stock.php): остаток одного товара из карточки.
//  POST /api/seller/products/{id}/stock
//    {mode: "set"|"delta", qty: "12.5" (для delta — со знаком), comment?, dry_run?}
//    + Idempotency-Key — повтор после обрыва не меняет остаток второй раз.
//  Склад («Магазин»/«Ресторан») — проведённая инвентаризация по основному складу;
//  витрина — правка stock_qty пачкой массовой правки. Количества в ответе — строки.
//  Паритет с Android (StockSetDialog.kt, DtoStockCard.kt).
// ============================================================================

struct StockCardDoc: Decodable {
    @LenientInt var id: Int?
    let number: String?
}

struct StockCardResult: Decodable {
    /// documents (склад, инвентаризация) | direct (витрина, поле товара).
    let mode: String?
    @LenientBool var dryRun: Bool?
    @LenientBool var changed: Bool?
    let warehouse: String?
    @LenientDecimal var qtyBefore: Decimal?
    @LenientDecimal var qtyAfter: Decimal?
    /// Общий остаток товара после (по всем складам).
    @LenientDecimal var stockQty: Decimal?
    let unit: String?
    let document: StockCardDoc?
    let message: String?
    enum CodingKeys: String, CodingKey {
        case mode, changed, warehouse, unit, document, message
        case dryRun = "dry_run"
        case qtyBefore = "qty_before"
        case qtyAfter = "qty_after"
        case stockQty = "stock_qty"
    }
}

extension API {
    /// dryRun — только предпросмотр (без ключа повтора); иначе — с ключом окна (keys).
    /// Отказы — APIDetailedError (поле qty, коды not_stock_item и т.п.).
    func productStock(productId: Int, mode: String, qty: String, comment: String?,
                      dryRun: Bool, keys: IdempotencyKeys?) async throws -> StockCardResult {
        var body: [String: Any?] = ["mode": mode, "qty": qty]
        if let c = comment, !c.isEmpty { body["comment"] = c }
        let path = "api/seller/products/\(productId)/stock"
        if dryRun {
            body["dry_run"] = true
            return try await postDetailed(path, body: body, as: StockCardResult.self)
        }
        return try await postKeyed(path, body: body, as: StockCardResult.self, detailed: true, keys: keys)
    }
}
