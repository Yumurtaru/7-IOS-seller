import Foundation

// ============================================================================
//  Круг В (п. 11, 16): чистая логика журнала чеков, разборов, табеля и чаевых —
//  период в даты, подписи исхода, количества, часы. Тексты — как в кабинете
//  (seller-check-journal.js, theft-analytics.js) и в общем файле текстов.
// ============================================================================

enum CJLogic {
    // ── Период ──────────────────────────────────────────────────────────────
    /// Чип периода (SRPeriodSel.code) → from/to "yyyy-MM-dd" по календарю телефона (как кабинет:
    /// даты браузера). nil — «Период…», а обе даты ещё не выбраны: запрос не шлём.
    static func range(code: String, from: Date?, to: Date?,
                      now: Date = Date(), calendar: Calendar = .current) -> (from: String, to: String)? {
        let today = calendar.startOfDay(for: now)
        func shift(_ days: Int) -> Date { calendar.date(byAdding: .day, value: days, to: today) ?? today }
        let monthStart = calendar.date(from: calendar.dateComponents([.year, .month], from: today)) ?? today
        switch code {
        case "today":
            return (from: DateFmt.ymd(today), to: DateFmt.ymd(today))
        case "yesterday":
            let y = shift(-1)
            return (from: DateFmt.ymd(y), to: DateFmt.ymd(y))
        case "30days":
            return (from: DateFmt.ymd(shift(-29)), to: DateFmt.ymd(today))
        case "90days":
            return (from: DateFmt.ymd(shift(-89)), to: DateFmt.ymd(today))
        case "month":
            return (from: DateFmt.ymd(monthStart), to: DateFmt.ymd(today))
        case "prev_month":
            let prevStart = calendar.date(byAdding: .month, value: -1, to: monthStart) ?? monthStart
            let prevEnd = calendar.date(byAdding: .day, value: -1, to: monthStart) ?? monthStart
            return (from: DateFmt.ymd(prevStart), to: DateFmt.ymd(prevEnd))
        case "custom":
            guard let f = from, let t = to else { return nil }
            return (from: DateFmt.ymd(f), to: DateFmt.ymd(max(f, t)))
        default:   // "7days" и всё незнакомое
            return (from: DateFmt.ymd(shift(-6)), to: DateFmt.ymd(today))
        }
    }

    // ── Числа ───────────────────────────────────────────────────────────────
    private static let qtyFormatter: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.locale = Locale(identifier: "ru_RU")
        f.groupingSeparator = "\u{00A0}"
        f.decimalSeparator = ","
        f.minimumFractionDigits = 0
        f.maximumFractionDigits = 3
        return f
    }()
    private static let shortFormatter: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.locale = Locale(identifier: "ru_RU")
        f.groupingSeparator = "\u{00A0}"
        f.decimalSeparator = ","
        f.minimumFractionDigits = 0
        f.maximumFractionDigits = 2
        return f
    }()

    /// Количество: «2», «0,25», «1,125»; nil — «—».
    static func qty(_ v: Double?) -> String {
        guard let v, v.isFinite else { return "—" }
        return qtyFormatter.string(from: NSNumber(value: v)) ?? String(v)
    }

    /// Доля/множитель: «12,5».
    static func num(_ v: Double?) -> String {
        guard let v, v.isFinite else { return "—" }
        return shortFormatter.string(from: NSNumber(value: v)) ?? String(v)
    }

    /// Часы "7.50" → «7,5 ч».
    static func hours(_ v: Decimal?) -> String {
        let n = NSDecimalNumber(decimal: v ?? 0)
        return (shortFormatter.string(from: n) ?? n.stringValue) + "\u{00A0}ч"
    }

    /// Сумма или «—».
    static func money(_ v: Decimal?) -> String {
        guard let v else { return "—" }
        return Money.rub(v)
    }

    /// Уровень риска чека: 2 — от 60, 1 — от порога (30), 0 — ниже.
    static func riskLevel(_ score: Int?, suspicious: Int = 30) -> Int {
        let s = score ?? 0
        if s >= 60 { return 2 }
        return s >= suspicious ? 1 : 0
    }

    // ── Даты как в кабинете (строка сервера без перевода пояса) ─────────────
    /// "2026-11-30 14:05:09" → «30.11.2026 14:05:09».
    static func dateTime(_ s: String?) -> String {
        guard let s, s.count >= 16 else { return s ?? "" }
        let c = Array(s)
        guard c[4] == "-", c[7] == "-", c[13] == ":" else { return s }
        let day = String(c[8...9]) + "." + String(c[5...6]) + "." + String(c[0...3])
        let time = s.count >= 19 ? String(c[11...18]) : String(c[11...15])
        return day + " " + time
    }

    /// "… 14:05:09" → «14:05:09» (или «14:05»).
    static func hm(_ s: String?) -> String {
        guard let s, s.count >= 16 else { return "" }
        let c = Array(s)
        return s.count >= 19 ? String(c[11...18]) : String(c[11...15])
    }

    /// "2026-11-30 14:05:09" → «30.11, 14:05».
    static func dayMonthTime(_ s: String?) -> String {
        guard let s, s.count >= 16 else { return s ?? "" }
        let c = Array(s)
        return String(c[8...9]) + "." + String(c[5...6]) + ", " + String(c[11...15])
    }

    // ── Исход чека (outcomeText кабинета) ───────────────────────────────────
    static let payWords: [String: String] = [
        "cash": "наличными", "card": "картой", "sbp": "по СБП", "mixed": "смешанно",
        "giftcard": "подарочной картой", "credit": "в счёт", "online": "онлайн",
    ]

    /// (текст, плохой исход).
    static func outcome(_ o: CJCheckOutcome?, status: String?) -> (text: String, bad: Bool) {
        let code = o?.code ?? status ?? ""
        switch code {
        case "paid":
            var t = "оплачен"
            if let m = o?.method, !m.isEmpty { t += " " + (payWords[m] ?? m) }
            if let oid = o?.orderId { t += " · заказ №\(o?.orderNumber ?? oid)" }
            if o?.assumed == true { t += " (предположительно)" }
            return (t, false)
        case "cleared": return ("очищен, не оплачен", true)
        case "emptied": return ("все позиции удалены, не оплачен", true)
        case "voided": return ("оплата отменена", true)
        default: return ("не оплачен", false)
        }
    }

    /// Номер чека для заголовка: только у оплаченного.
    static func receiptNumber(_ c: CJCheck) -> Int? {
        guard (c.outcome?.code ?? c.status) == "paid" else { return nil }
        return c.outcome?.number ?? c.outcome?.receiptNumber ?? c.outcome?.orderNumber ?? c.number
    }

    /// Изменения были (иначе — один чек «Изменений в чеке не было»).
    static func hasChanges(_ c: CJCheck) -> Bool {
        guard let cmp = c.compare else { return !c.changes.isEmpty }
        if !c.changes.isEmpty || cmp.partial == true { return true }
        let d = cmp.delta ?? 0
        let eps = Decimal(4) / Decimal(1000)
        return (d < 0 ? -d : d) > eps
    }

    /// «причина: …» / «причина не указана» · кассир · время · «подтвердил: …» — строка под чеком.
    static func summaryLine(_ c: CJCheck) -> String {
        var reasons: [String] = []
        var approved: [String] = []
        for x in c.changes {
            if let r = x.reason, !r.isEmpty, !reasons.contains(r) { reasons.append(r) }
            if let a = x.approvedBy, !a.isEmpty, !approved.contains(a) { approved.append(a) }
        }
        let cuts = c.changes.contains { ["remove", "qty", "clear"].contains($0.kind ?? "") }
        var parts: [String] = []
        if !reasons.isEmpty { parts.append("причина: " + reasons.joined(separator: ", ")) }
        else if cuts { parts.append("причина не указана") }
        let who = (c.cashier ?? "").isEmpty ? (c.changes.first?.cashier ?? "") : (c.cashier ?? "")
        if !who.isEmpty { parts.append(who) }
        if let last = c.changes.last?.at { let t = hm(last); if !t.isEmpty { parts.append(t) } }
        if !approved.isEmpty { parts.append("подтвердил: " + approved.joined(separator: ", ")) }
        return parts.joined(separator: " · ")
    }

    /// Текст для поиска по видеокамерам (как «Скопировать время» кабинета).
    static func copyText(_ c: CJCheck) -> String {
        let cashier = (c.cashier ?? "").isEmpty ? "—" : (c.cashier ?? "")
        return "Чек \(dateTime(c.openedAt)) – \(hm(c.lastAt)) · \(c.register ?? "Касса") · кассир \(cashier)"
    }

    /// Ключ журнала — 32 hex: только по нему есть карточка с шагами.
    static func isJournalKey(_ key: String?) -> Bool {
        guard let key, key.count == 32 else { return false }
        return key.allSatisfy { $0.isHexDigit }
    }

    /// Шаг «было N → стало M» (количество), если есть.
    static func stepQty(_ s: CJStep) -> String? {
        guard s.qtyBefore != nil || s.qtyAfter != nil else { return nil }
        return "было \(qty(s.qtyBefore)) → стало \(qty(s.qtyAfter))"
    }

    // ── Разборы ─────────────────────────────────────────────────────────────
    static let caseChips: [(code: String, title: String)] = [
        ("open", "Открытые"), ("new", "Не разобрано"), ("in_work", "В работе"), ("escalated", "Передано"),
        ("violation", "Нарушения"), ("training", "Обучение"), ("normal", "Норма"), ("", "Все"),
    ]
    static let caseStatusLabels: [String: String] = [
        "new": "Не разобрано", "in_work": "В работе", "normal": "Проверено — норма",
        "training": "Ошибка — проведено обучение", "violation": "Нарушение", "escalated": "Передано руководству",
    ]
    static let finalStatuses: Set<String> = ["normal", "training", "violation"]

    /// Статусы, доступные из текущего (текущий — первым), по transitions сервера.
    static func allowedStatuses(current: String, transitions: [String: [String]]) -> [String] {
        var out = [current]
        for s in transitions[current] ?? [] where !out.contains(s) { out.append(s) }
        return out
    }

    /// Ущерб из поля: пусто — nil (снять), иначе строго число ≥ 0 с копейками. .failure — ошибка ввода.
    static func damage(_ text: String) -> Result<Decimal?, CJInputError> {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return .success(nil) }
        guard let d = Money.strict(t), d >= 0, d <= 10_000_000 else { return .failure(CJInputError()) }
        return .success(d)
    }

    /// Деньги для тела запроса: "1250.5" (точка, без пробелов).
    static func plain(_ d: Decimal) -> String {
        NSDecimalNumber(decimal: d).stringValue
    }
}

struct CJInputError: Error {}
