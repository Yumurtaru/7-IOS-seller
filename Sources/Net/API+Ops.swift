import Foundation

// ============================================================================
//  Листы ожидания и брони столов.
// ============================================================================

extension API {

    /// Кто ждёт товар и кто ждёт снижения цены.
    func waitlist() async throws -> WaitlistResponse {
        try await get("api/seller/waitlist", as: WaitlistResponse.self)
    }

    /// Брони столов. Фильтры сервера: status и date (YYYY-MM-DD).
    func reservations(status: String? = nil, date: String? = nil) async throws -> [TableReservation] {
        var q: [String: String] = [:]
        if let status, !status.isEmpty { q["status"] = status }
        if let date, !date.isEmpty { q["date"] = date }
        return try await get("api/seller/reservations", query: q, as: [TableReservation].self)
    }

    /// confirmed | rejected | cancelled | seated — список валидируется сервером.
    func setReservationStatus(id: Int, status: String) async throws {
        _ = try await post("api/seller/reservations/\(id)/status", body: ["status": status], as: Phase2BoolAck.self)
    }

    /// П-95.11/12: с ключом повтора (Idempotency-Key) — «Сохранить» после обрыва не делает вторую бронь;
    /// в ответе deposit_url — ссылка на оплату депозита сразу (старый сервер поля не шлёт — nil).
    /// Новая бронь из приложения (звонок гостя). Сервер (tables.php) ставит её сразу
    /// «Подтверждена»; стол — только свой; вместимость и занятость стола — 409 с текстом.
    /// date "yyyy-MM-dd", time "HH:mm" — стенные часы заведения.
    func createReservation(date: String, time: String, guests: Int, durationMin: Int,
                           tableId: Int?, name: String, phone: String, comment: String) async throws -> ReservationCreatedAck {
        var body: [String: Any?] = [
            "date": date, "time": time, "guests": guests, "duration_min": durationMin,
            "name": name, "phone": phone, "comment": comment,
        ]
        if let tableId, tableId > 0 { body["table_id"] = tableId }
        return try await postKeyed("api/seller/reservations", body: body, as: ReservationCreatedAck.self)
    }

    /// Настройка депозита брони — нужен refund_hours для окна отмены.
    func reservationDepositSettings() async throws -> ReservationDepositSettings {
        try await get("api/seller/service-charge/deposit", as: ReservationDepositSettings.self)
    }
}
