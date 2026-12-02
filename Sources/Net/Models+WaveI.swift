import Foundation

// ============================================================================
//  Круг И: ответы сайта П-96…П-100 для продавца (разделы 122–123).
//  Все поля необязательные: старый сервер их не шлёт — прежнее поведение.
// ============================================================================

/// GET /api/seller/cancel-reasons → {items:[{code,label}]}.
struct CancelReasonItem: Decodable, Identifiable, Hashable {
    var code: String
    var label: String
    var id: String { code }

    enum CodingKeys: String, CodingKey { case code, label }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        code = ((try? c.decodeIfPresent(LenientString.self, forKey: .code)) ?? nil)?.wrappedValue ?? ""
        label = ((try? c.decodeIfPresent(LenientString.self, forKey: .label)) ?? nil)?.wrappedValue ?? ""
    }
}

struct CancelReasonsData: Decodable {
    var items: [CancelReasonItem] = []
    enum CodingKeys: String, CodingKey { case items }
    init(from decoder: Decoder) throws {
        guard let c = try? decoder.container(keyedBy: CodingKeys.self) else { return }
        let all = (try? c.decodeIfPresent([CancelReasonItem].self, forKey: .items)) ?? nil
        items = (all ?? []).filter { !$0.code.isEmpty && !$0.label.isEmpty }
    }
}

/// POST orders/{id}/cancel → {cancelled, refund_due?:{return_id, amount}}.
struct OrderCancelAck: Decodable {
    var refundAmount: Decimal?
    var hasRefundDue = false

    enum CodingKeys: String, CodingKey { case refundDue = "refund_due" }
    private struct Due: Decodable {
        @LenientDecimal var amount: Decimal?
        enum CodingKeys: String, CodingKey { case amount }
    }
    init(from decoder: Decoder) throws {
        guard let c = try? decoder.container(keyedBy: CodingKeys.self) else { return }
        if let d = (try? c.decodeIfPresent(Due.self, forKey: .refundDue)) ?? nil {
            hasRefundDue = true
            refundAmount = d.amount
        }
    }

    /// Текст для продавца: заявка на возврат создана, возврат проведёт модератор.
    var refundNotice: String? {
        guard hasRefundDue else { return nil }
        let sum = Money.rub(refundAmount ?? 0)
        return "Заказ был оплачен онлайн — создана заявка на возврат \(sum) покупателю. Возврат проведёт модератор"
    }
}

/// DELETE services/{id} → {deleted, archived}.
struct ServiceDeleteAck: Decodable {
    var archived = false
    enum CodingKeys: String, CodingKey { case archived }
    init(from decoder: Decoder) throws {
        guard let c = try? decoder.container(keyedBy: CodingKeys.self) else { return }
        archived = (((try? c.decodeIfPresent(LenientBool.self, forKey: .archived)) ?? nil)?.wrappedValue) ?? false
    }
}

/// Строка errors.bookings[] при 409 has_future_bookings.
struct FutureBookingLine {
    let dailyNumber: Int?
    let orderId: Int?
    let date: String
    let time: String
    let client: String

    var text: String {
        var parts: [String] = []
        if let n = dailyNumber ?? orderId { parts.append("№\(n)") }
        let when = [date, String(time.prefix(5))].filter { !$0.isEmpty }.joined(separator: " ")
        if !when.isEmpty { parts.append(when) }
        if !client.isEmpty { parts.append(client) }
        return parts.joined(separator: " · ")
    }

    /// Разбор строки JSON из APIDetailedError.extras["bookings_json"]; нет или не разобралось — пусто.
    static func parse(_ json: String?) -> [FutureBookingLine] {
        guard let json, let data = json.data(using: .utf8),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        func str(_ v: Any?) -> String {
            if let s = v as? String { return s.trimmingCharacters(in: .whitespacesAndNewlines) }
            if let n = v as? NSNumber { return n.stringValue }
            return ""
        }
        return arr.map { r in
            FutureBookingLine(dailyNumber: Int(str(r["daily_number"])), orderId: Int(str(r["order_id"])),
                              date: str(r["date"]), time: str(r["time_start"]), client: str(r["client"]))
        }
    }
}

extension DateFmt {
    /// Круг И: граница акции из ISO со смещением города (starts_at_ts/ends_at_ts) — часы города как есть,
    /// без перевода в пояс телефона. Нет значения или не разобралось — прежняя подпись shortPeriod(fallback).
    static func cityWallOr(_ ts: String?, _ fallback: String) -> String {
        if let t = ts?.trimmingCharacters(in: .whitespaces), t.count >= 19, t.contains("T") {
            let wallStr = String(t.prefix(19)).replacingOccurrences(of: "T", with: " ")
            let out = wall(wallStr)
            if !out.isEmpty { return out }
        }
        return shortPeriod(fallback)
    }
}
