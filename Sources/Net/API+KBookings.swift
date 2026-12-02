import Foundation

// ============================================================================
//  Круг К: перенос записи на услугу, изменение брони жилья, записи за период.
//  Ручки сервера (раздел 122–123); старый сервер отвечает 404/405 — экран
//  говорит «функция ещё не включена на сервере» (KMove.isNoRoute).
// ============================================================================

extension API {
    /// GET /api/seller/bookings?from=&to= (ГГГГ-ММ-ДД). 422 — текст сервера (APIError.server).
    /// from/to nil — как прежний bookings(status:).
    func bookingsPeriod(status: String?, from: String?, to: String?) async throws -> [Booking] {
        var q: [String: String] = [:]
        if let s = status, !s.isEmpty { q["status"] = s }
        if let f = from, !f.isEmpty { q["from"] = f }
        if let t = to, !t.isEmpty { q["to"] = t }
        return try await get("api/seller/bookings", query: q, as: [Booking].self)
    }

    /// POST /api/seller/bookings/order/{order}/reschedule {slot_id, accept_price?}.
    /// Отказ приходит APIDetailedError (status, code, fields): 409 price_changed — errors.price / old_price.
    func rescheduleBooking(orderId: Int, slotId: Int, acceptPrice: Bool) async throws {
        var body: [String: Any?] = ["slot_id": slotId]
        if acceptPrice { body["accept_price"] = true }
        _ = try await postDetailedStatus("api/seller/bookings/order/\(orderId)/reschedule", body: body, as: EmptyData.self)
    }

    /// POST /api/seller/lodging-bookings/{id}/move — только изменённые поля.
    /// Отказ — APIDetailedError: 409 price_changed (errors.total / old_total), refund_first, changed, bad_status.
    func moveLodgingBooking(id: Int, changes: [String: Any?], acceptPrice: Bool) async throws {
        var body = changes
        if acceptPrice { body["accept_price"] = true }
        _ = try await postDetailedStatus("api/seller/lodging-bookings/\(id)/move", body: body, as: EmptyData.self)
    }
}

/// Помощники разбора отказов переноса/изменения.
enum KMove {
    static let notEnabledText = "Обновите приложение позже — функция ещё не включена на сервере"

    /// Ручки нет на сервере: 405/no_route или 404 без кода и без текста (ответ веб-сервера).
    static func isNoRoute(_ error: Error) -> Bool {
        if API.isNoRoute(error) { return true }
        guard let e = error as? APIDetailedError else { return false }
        return e.status == 404 && e.code == nil && e.serverError == nil
    }

    /// Текст ошибки для человека: «нет ручки» — подсказка, иначе человеческая первая строка
    /// сервера (без дописанных кодов полей: no_rooms, errors.reason и т.п.).
    static func text(_ error: Error) -> String {
        if isNoRoute(error) { return notEnabledText }
        if let e = error as? APIDetailedError, e.status >= 400, e.status < 500, e.status != 429,
           let s = e.serverError {
            let first = s.split(whereSeparator: { $0.isNewline }).first.map { String($0) } ?? ""
            let line = first.trimmingCharacters(in: .whitespaces)
            if !line.isEmpty { return line }
        }
        return API.userText(error)
    }

    /// 409 price_changed: «Цена изменилась: было X ₽, стало Y ₽. Перенести по новой цене?»
    /// newKey/oldKey — поля errors ("price"/"old_price" у записи, "total"/"old_total" у брони).
    /// nil — отказ другой (или суммы не пришли: тогда экран покажет текст сервера).
    static func priceChangeQuestion(_ error: Error, newKey: String, oldKey: String, verb: String) -> String? {
        guard let e = error as? APIDetailedError, e.status == 409, e.code == "price_changed" else { return nil }
        guard let n = e.fields[newKey]?.first.flatMap({ Decimal(string: $0.trimmingCharacters(in: .whitespaces)) }),
              let o = e.fields[oldKey]?.first.flatMap({ Decimal(string: $0.trimmingCharacters(in: .whitespaces)) })
        else { return "\(e.message) \(verb) по новой цене?" }
        return "Цена изменилась: было \(Money.rub(o)), стало \(Money.rub(n)). \(verb) по новой цене?"
    }

    /// «ГГГГ-ММ-ДД» → Date (григорианский календарь, полдень — без сдвигов поясов).
    static func date(fromYmd s: String?) -> Date? {
        guard let s, s.count >= 10 else { return nil }
        let p = s.prefix(10).split(separator: "-").compactMap { Int($0) }
        guard p.count == 3 else { return nil }
        var c = DateComponents()
        c.year = p[0]; c.month = p[1]; c.day = p[2]; c.hour = 12
        return LodgingFormat.gregorian.date(from: c)
    }
}
