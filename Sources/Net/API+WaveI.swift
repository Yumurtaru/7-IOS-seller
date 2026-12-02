import Foundation

// Круг И: новые вызовы seller-API (ответы сайта П-96…П-100).
extension API {
    /// GET /api/seller/cancel-reasons. Любая ошибка (404/HTML на старом сервере) — nil: экран отмены остаётся прежним.
    func cancelReasons() async -> [CancelReasonItem]? {
        guard let d = try? await get("api/seller/cancel-reasons", as: CancelReasonsData.self), !d.items.isEmpty else { return nil }
        return d.items
    }

    /// POST orders/{id}/cancel с причиной из списка. reason_code/note — новые ключи; courier_cash_refused — как раньше.
    func cancelOrder(id: Int, reasonCode: String, note: String?, cashRefused: Bool = false) async throws -> OrderCancelAck {
        var body: [String: Any?] = ["reason_code": reasonCode]
        if let n = note?.trimmingCharacters(in: .whitespacesAndNewlines), !n.isEmpty { body["note"] = n }
        if cashRefused { body["courier_cash_refused"] = true }
        return try await post("api/seller/orders/\(id)/cancel", body: body, as: OrderCancelAck.self)
    }

    /// DELETE services/{id}: 409 has_future_bookings приходит APIDetailedError (extras["bookings_json"]).
    func deleteServiceDetailed(id: Int) async throws -> ServiceDeleteAck {
        try await deleteDetailed("api/seller/services/\(id)", as: ServiceDeleteAck.self)
    }
}
