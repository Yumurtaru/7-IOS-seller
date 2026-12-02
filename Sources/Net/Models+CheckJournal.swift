import Foundation

// ============================================================================
//  Круг В (п. 11, 16): «Журнал чеков», «Удалённые из чеков», «Разборы
//  отклонений» (аналитика краж), «Табель», «Чаевые» — только то, что сервер
//  уже отдаёт (routes/seller_check_journal.php + core/CheckJournal.php,
//  core/CheckVoids.php; routes/seller_theft_analytics.php + core/TheftAnalytics.php;
//  routes/seller_staff_hr.php + core/StaffHr.php; routes/seller_hall_money.php + core/Tips.php).
//  Деньги — строками "0.00" (@LenientDecimal), количества — числом JSON
//  (@LenientDouble), счётчики — @LenientInt. Каждое поле необязательно:
//  поле не того типа даёт nil/пусто, а не ошибку всего ответа.
// ============================================================================

private struct CJAnyKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { self.stringValue = String(intValue) }
}

// ── GET /api/seller/check-journal и /api/seller/check-voids ────────────────
struct CJListResponse: Decodable {
    @SRList var checks: [CJCheck]
    @SRObject var summary: CJSummary?
    @SRList var cashiers: [CJCashier]
    /// Только у «Удалённых из чеков»: причины удалений за период.
    @SRList var reasons: [CJReason]
    @SRList var registers: [CJRegister]
    @LenientBool var hasMore: Bool?
    @LenientInt var total: Int?
    @LenientInt var page: Int?
    @SRObject var period: SRPeriod?
    /// Порог «подозрительного» чека (CheckJournal::SUSPICIOUS = 30).
    @LenientInt var suspiciousFrom: Int?

    enum CodingKeys: String, CodingKey {
        case checks, summary, cashiers, reasons, registers, total, page, period
        case hasMore = "has_more"
        case suspiciousFrom = "suspicious_from"
    }
}

struct CJSummary: Decodable {
    @LenientInt var checks: Int?
    @LenientInt var removedPositions: Int?
    @LenientDecimal var removedSum: Decimal?
    @LenientInt var clearedChecks: Int?
    @LenientInt var riskyChecks: Int?
    /// Журнал: сумма оплаченных чеков; «Удалённые»: выручка кассы (sales_sum).
    @LenientDecimal var paidSum: Decimal?
    @LenientDecimal var salesSum: Decimal?
    @LenientDouble var sharePct: Double?
    @LenientInt var legacyChecks: Int?
    @LenientBool var legacyTruncated: Bool?

    enum CodingKeys: String, CodingKey {
        case checks
        case removedPositions = "removed_positions"
        case removedSum = "removed_sum"
        case clearedChecks = "cleared_checks"
        case riskyChecks = "risky_checks"
        case paidSum = "paid_sum"
        case salesSum = "sales_sum"
        case sharePct = "share_pct"
        case legacyChecks = "legacy_checks"
        case legacyTruncated = "legacy_truncated"
    }
}

struct CJCashier: Decodable {
    @LenientString var cashier: String?
    @LenientInt var checks: Int?
    /// «Удалённые»: чеков с удалениями.
    @LenientInt var checksWithCuts: Int?
    @LenientInt var removals: Int?
    @LenientDecimal var removedSum: Decimal?
    @LenientInt var clears: Int?
    @LenientInt var riskyChecks: Int?
    @LenientDouble var avgScore: Double?
    @LenientDecimal var salesSum: Decimal?
    @LenientDouble var sharePct: Double?
    @LenientDouble var timesAvg: Double?

    enum CodingKeys: String, CodingKey {
        case cashier, checks, removals, clears
        case checksWithCuts = "checks_with_cuts"
        case removedSum = "removed_sum"
        case riskyChecks = "risky_checks"
        case avgScore = "avg_score"
        case salesSum = "sales_sum"
        case sharePct = "share_pct"
        case timesAvg = "times_avg"
    }
}

struct CJReason: Decodable {
    @LenientString var reason: String?
    @LenientInt var count: Int?
    @LenientDecimal var sum: Decimal?
}

struct CJRegister: Decodable {
    @LenientString var key: String?
    @LenientString var name: String?
}

struct CJFlag: Decodable {
    @LenientString var code: String?
    @LenientString var label: String?
}

struct CJRisk: Decodable {
    @LenientInt var score: Int?
    @SRList var flags: [CJFlag]
}

/// Строка «было / стало» (CheckJournal::diffLines): st — added | removed | reduced | increased | price | same.
struct CJLine: Decodable {
    @LenientInt var p: Int?
    @LenientString var n: String?
    @LenientDouble var q0: Double?
    @LenientDouble var q1: Double?
    @LenientDecimal var pr0: Decimal?
    @LenientDecimal var pr1: Decimal?
    @LenientDecimal var s0: Decimal?
    @LenientDecimal var s1: Decimal?
    @LenientString var st: String?
}

struct CJCompare: Decodable {
    @SRList var lines: [CJLine]
    @LenientDecimal var beforeTotal: Decimal?
    @LenientDecimal var afterTotal: Decimal?
    @LenientDecimal var delta: Decimal?
    @LenientBool var partial: Bool?
    @LenientString var note: String?

    enum CodingKeys: String, CodingKey {
        case lines, delta, partial, note
        case beforeTotal = "before_total"
        case afterTotal = "after_total"
    }
}

/// «Что изменилось»: kind — remove | qty | clear | price | discount | void.
struct CJChange: Decodable {
    @LenientString var at: String?
    @LenientString var kind: String?
    @LenientString var name: String?
    @LenientDouble var q0: Double?
    @LenientDouble var q1: Double?
    @LenientInt var items: Int?
    @LenientDecimal var amount: Decimal?
    @LenientString var reason: String?
    @LenientString var approvedBy: String?
    @LenientString var cashier: String?

    enum CodingKeys: String, CodingKey {
        case at, kind, name, q0, q1, items, amount, reason, cashier
        case approvedBy = "approved_by"
    }
}

/// Исход чека (CheckJournal::outcome): code — paid | cleared | emptied | voided | open | …
struct CJCheckOutcome: Decodable {
    @LenientString var code: String?
    @LenientString var label: String?
    @LenientDecimal var total: Decimal?
    @LenientString var method: String?
    @LenientInt var orderId: Int?
    @LenientInt var orderNumber: Int?
    @LenientInt var receiptNumber: Int?
    @LenientInt var number: Int?
    @LenientBool var assumed: Bool?

    enum CodingKeys: String, CodingKey {
        case code, label, total, method, number, assumed
        case orderId = "order_id"
        case orderNumber = "order_number"
        case receiptNumber = "receipt_number"
    }
}

/// Шаг чека «было / стало» (CheckJournal::replay, у старых касс — CheckVoids::legacyStep).
struct CJStep: Decodable {
    @LenientInt var seq: Int?
    @LenientString var at: String?
    @LenientString var action: String?
    @LenientString var label: String?
    @LenientString var cashier: String?
    @LenientString var lineName: String?
    @LenientDouble var qtyBefore: Double?
    @LenientDouble var qtyAfter: Double?
    @LenientDecimal var priceBefore: Decimal?
    @LenientDecimal var priceAfter: Decimal?
    @LenientDecimal var amount: Decimal?
    @LenientString var reason: String?
    @LenientString var approvedBy: String?
    @LenientBool var discrepancy: Bool?
    /// remove | qty | clear — шаг уменьшил чек; nil — нет.
    @LenientString var cut: String?
    @LenientDecimal var cutSum: Decimal?
    @LenientDecimal var totalBefore: Decimal?
    @LenientDecimal var totalAfter: Decimal?
    @LenientDecimal var delta: Decimal?
    @SRList var lines: [CJLine]
    @LenientInt var secsInCart: Int?

    enum CodingKeys: String, CodingKey {
        case seq, at, action, label, cashier, amount, reason, discrepancy, cut, delta, lines
        case lineName = "line_name"
        case qtyBefore = "qty_before"
        case qtyAfter = "qty_after"
        case priceBefore = "price_before"
        case priceAfter = "price_after"
        case approvedBy = "approved_by"
        case cutSum = "cut_sum"
        case totalBefore = "total_before"
        case totalAfter = "total_after"
        case secsInCart = "secs_in_cart"
    }
}

/// Чек журнала (CheckJournal::item + enrich) или чек старой кассы (CheckVoids::legacyChecks, source = audit).
struct CJCheck: Decodable {
    /// 32 hex у журнала; у старых касс бывает null (сгруппировано по времени).
    @LenientString var checkKey: String?
    /// journal | audit
    @LenientString var source: String?
    @LenientString var note: String?
    @LenientString var register: String?
    @LenientString var cashier: String?
    @LenientString var openedAt: String?
    @LenientString var lastAt: String?
    @LenientString var closedAt: String?
    @LenientString var status: String?
    @LenientString var statusLabel: String?
    @LenientInt var orderId: Int?
    @LenientDecimal var totalMax: Decimal?
    @LenientDecimal var totalPaid: Decimal?
    @LenientInt var removedCount: Int?
    @LenientDecimal var removedSum: Decimal?
    @LenientInt var qtyCutCount: Int?
    @LenientInt var priceChanges: Int?
    @LenientDecimal var discountSum: Decimal?
    @LenientInt var payCancels: Int?
    @SRObject var risk: CJRisk?
    @LenientInt var mergedFragments: Int?
    @SRObject var compare: CJCompare?
    @SRList var changes: [CJChange]
    @SRObject var outcome: CJCheckOutcome?
    @LenientInt var number: Int?
    /// Только у старых касс — шаги приходят сразу в списке (у журнала — null, шаги в карточке).
    @SRList var steps: [CJStep]

    enum CodingKeys: String, CodingKey {
        case source, note, register, cashier, status, risk, compare, changes, outcome, number, steps
        case checkKey = "check_key"
        case openedAt = "opened_at"
        case lastAt = "last_at"
        case closedAt = "closed_at"
        case statusLabel = "status_label"
        case orderId = "order_id"
        case totalMax = "total_max"
        case totalPaid = "total_paid"
        case removedCount = "removed_count"
        case removedSum = "removed_sum"
        case qtyCutCount = "qty_cut_count"
        case priceChanges = "price_changes"
        case discountSum = "discount_sum"
        case payCancels = "pay_cancels"
        case mergedFragments = "merged_fragments"
    }
}

// ── GET /api/seller/check-journal/{check_key} ───────────────────────────────
struct CJCard: Decodable {
    @SRObject var check: CJCheck?
    @SRList var steps: [CJStep]
    @SRObject var order: CJOrder?

    enum CodingKeys: String, CodingKey { case check, steps, order }
}

struct CJOrder: Decodable {
    @LenientInt var orderId: Int?
    @LenientInt var number: Int?
    @LenientDecimal var total: Decimal?
    @LenientString var payment: String?
    @LenientDecimal var paidCash: Decimal?
    @LenientDecimal var paidCard: Decimal?
    @LenientString var paidAt: String?
    @LenientString var status: String?
    @SRList var items: [CJOrderItem]

    enum CodingKeys: String, CodingKey {
        case number, total, payment, status, items
        case orderId = "order_id"
        case paidCash = "paid_cash"
        case paidCard = "paid_card"
        case paidAt = "paid_at"
    }
}

struct CJOrderItem: Decodable {
    @LenientString var name: String?
    @LenientDouble var qty: Double?
    @LenientDecimal var price: Decimal?
    @LenientDecimal var sum: Decimal?
}

// ── GET /api/seller/theft-analytics/cases ───────────────────────────────────
struct TheftCasesList: Decodable {
    /// false — таблица разборов недоступна: отклонения видны, сохранить вердикт нельзя.
    @LenientBool var enabled: Bool?
    @SRObject var period: SRPeriod?
    @SRList var items: [TheftCaseItem]
    @LenientInt var total: Int?
    /// new, in_work, normal, training, violation, escalated, open, all.
    @SRIntMap var counts: [String: Int]?
    @LenientInt var outsidePeriod: Int?
    @SRList var statuses: [TheftStatus]
    @SRObject var transitions: TheftTransitions?
    @SRList var assignees: [TheftAssignee]

    enum CodingKeys: String, CodingKey {
        case enabled, period, items, total, counts, statuses, transitions, assignees
        case outsidePeriod = "outside_period"
    }
}

struct TheftStatus: Decodable {
    @LenientString var code: String?
    @LenientString var label: String?
}

struct TheftAssignee: Decodable {
    @LenientInt var userId: Int?
    @LenientString var name: String?

    enum CodingKeys: String, CodingKey {
        case name
        case userId = "user_id"
    }
}

/// {статус: [куда можно перейти]} (TheftAnalytics::TRANSITIONS).
struct TheftTransitions: Decodable {
    var map: [String: [String]]
    init(map: [String: [String]]) { self.map = map }
    init(from decoder: Decoder) throws {
        var out: [String: [String]] = [:]
        if let c = try? decoder.container(keyedBy: CJAnyKey.self) {
            for key in c.allKeys {
                if let arr = try? c.decode([String].self, forKey: key) { out[key.stringValue] = arr }
            }
        }
        map = out
    }
}

/// Разбор (loss_cases → TheftAnalytics::caseOut).
struct TheftCaseState: Decodable {
    @LenientString var key: String?
    @LenientString var status: String?
    @LenientString var statusLabel: String?
    @LenientInt var assigneeUserId: Int?
    @LenientString var assignee: String?
    @LenientDecimal var damage: Decimal?
    @LenientString var note: String?
    @LenientString var updatedBy: String?
    @LenientString var updatedAt: String?

    enum CodingKeys: String, CodingKey {
        case key, status, assignee, damage, note
        case statusLabel = "status_label"
        case assigneeUserId = "assignee_user_id"
        case updatedBy = "updated_by"
        case updatedAt = "updated_at"
    }
}

/// Операция «Контроля потерь» + разбор (TheftAnalytics::incSlim + mergeCases).
struct TheftCaseItem: Decodable {
    @LenientString var key: String?
    @LenientString var rule: String?
    @LenientString var title: String?
    /// critical | warning | info
    @LenientString var severity: String?
    @LenientString var detail: String?
    @LenientString var advice: String?
    @LenientString var actor: String?
    @LenientString var actorKey: String?
    @LenientDecimal var amount: Decimal?
    @LenientString var at: String?
    @LenientInt var orderId: Int?
    @LenientInt var receiptNumber: Int?
    @SRObject var caseState: TheftCaseState?
    @LenientString var status: String?
    @LenientString var statusLabel: String?
    @LenientBool var outsidePeriod: Bool?

    enum CodingKeys: String, CodingKey {
        case key, rule, title, severity, detail, advice, actor, amount, at, status
        case actorKey = "actor_key"
        case orderId = "order_id"
        case receiptNumber = "receipt_number"
        case caseState = "case"
        case statusLabel = "status_label"
        case outsidePeriod = "outside_period"
    }
}

// ── GET|PUT /api/seller/theft-analytics/cases/{key} ─────────────────────────
struct TheftCaseDetail: Decodable {
    @LenientBool var enabled: Bool?
    @LenientString var key: String?
    @SRObject var caseState: TheftCaseState?
    @LenientString var status: String?
    @SRList var history: [TheftHistoryEntry]
    @SRObject var transitions: TheftTransitions?
    @SRObject var snapshot: TheftSnapshot?

    enum CodingKeys: String, CodingKey {
        case enabled, key, status, history, transitions, snapshot
        case caseState = "case"
    }
}

struct TheftSnapshot: Decodable {
    @LenientString var title: String?
    @LenientString var detail: String?
    @LenientString var actor: String?
    @LenientString var at: String?
    @LenientDecimal var amount: Decimal?
    @LenientString var severity: String?
}

struct TheftHistoryEntry: Decodable {
    @LenientInt var id: Int?
    @LenientString var by: String?
    @LenientString var fromStatus: String?
    @LenientString var toStatus: String?
    @LenientString var fromLabel: String?
    @LenientString var toLabel: String?
    @LenientString var note: String?
    @LenientString var at: String?
    /// changes.damage = [было, стало] — показываем «стало».
    var damageTo: Decimal?
    /// changes.assignee есть — ответственный менялся.
    var assigneeChanged = false

    enum CodingKeys: String, CodingKey {
        case id, by, note, at, changes
        case fromStatus = "from_status"
        case toStatus = "to_status"
        case fromLabel = "from_label"
        case toLabel = "to_label"
    }

    private enum ChangeKeys: String, CodingKey { case damage, assignee }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        _id = try c.decode(LenientInt.self, forKey: .id)
        _by = try c.decode(LenientString.self, forKey: .by)
        _fromStatus = try c.decode(LenientString.self, forKey: .fromStatus)
        _toStatus = try c.decode(LenientString.self, forKey: .toStatus)
        _fromLabel = try c.decode(LenientString.self, forKey: .fromLabel)
        _toLabel = try c.decode(LenientString.self, forKey: .toLabel)
        _note = try c.decode(LenientString.self, forKey: .note)
        _at = try c.decode(LenientString.self, forKey: .at)
        // changes — объект {damage:[a,b], assignee:[a,b], note:true}; пустой — [] (PHP).
        if let ch = try? c.nestedContainer(keyedBy: ChangeKeys.self, forKey: .changes) {
            if let pair = try? ch.decode([LenientDecimal].self, forKey: .damage), pair.count >= 2 {
                damageTo = pair[1].wrappedValue
            }
            assigneeChanged = ch.contains(.assignee)
        }
    }
}

// ── GET /api/seller/staff/timesheet?from&to ─────────────────────────────────
struct HRTimesheet: Decodable {
    @LenientString var from: String?
    @LenientString var to: String?
    @SRList var employees: [HRTimesheetEmployee]
    /// Часы строкой "7.50".
    @LenientDecimal var totalHours: Decimal?

    enum CodingKeys: String, CodingKey {
        case from, to, employees
        case totalHours = "total_hours"
    }
}

struct HRTimesheetEmployee: Decodable {
    @LenientInt var employeeId: Int?
    @LenientString var name: String?
    @LenientDecimal var totalHours: Decimal?
    @SRList var days: [HRTimesheetDay]

    enum CodingKeys: String, CodingKey {
        case name, days
        case employeeId = "employee_id"
        case totalHours = "total_hours"
    }
}

struct HRTimesheetDay: Decodable {
    @LenientString var date: String?
    @LenientDecimal var hours: Decimal?
    @SRList var records: [HRTimesheetRecord]
}

struct HRTimesheetRecord: Decodable {
    @LenientInt var id: Int?
    /// ISO 8601 с поясом (HallMoney::iso).
    @LenientString var inAt: String?
    @LenientString var outAt: String?
    @LenientDecimal var hours: Decimal?
    @LenientBool var isOpen: Bool?
    /// station | manual
    @LenientString var source: String?
    @LenientBool var edited: Bool?
    @LenientBool var autoClosed: Bool?
    @LenientString var note: String?

    enum CodingKeys: String, CodingKey {
        case id, hours, source, edited, note
        case isOpen = "open"
        case inAt = "in_at"
        case outAt = "out_at"
        case autoClosed = "auto_closed"
    }
}

// ── GET /api/seller/tips/report?from&to ─────────────────────────────────────
struct TipsReport: Decodable {
    @LenientString var from: String?
    @LenientString var to: String?
    /// personal | pool_equal | pool_roles
    @LenientString var mode: String?
    @LenientDecimal var feePercent: Decimal?
    @SRList var employees: [TipsEmployeeRow]
    @LenientDecimal var unassigned: Decimal?
    @SRObject var totals: TipsTotals?
    @SRList var byDay: [TipsDayRow]

    enum CodingKeys: String, CodingKey {
        case from, to, mode, employees, unassigned, totals
        case feePercent = "fee_percent"
        case byDay = "by_day"
    }
}

struct TipsEmployeeRow: Decodable {
    @LenientInt var employeeId: Int?
    @LenientString var name: String?
    @LenientString var role: String?
    @LenientInt var count: Int?
    @LenientDecimal var personal: Decimal?
    @LenientDecimal var pool: Decimal?
    @LenientDecimal var gross: Decimal?
    @LenientDecimal var fee: Decimal?
    @LenientDecimal var net: Decimal?

    enum CodingKeys: String, CodingKey {
        case name, role, count, personal, pool, gross, fee, net
        case employeeId = "employee_id"
    }
}

struct TipsTotals: Decodable {
    @LenientDecimal var gross: Decimal?
    @LenientDecimal var fee: Decimal?
    @LenientDecimal var net: Decimal?
    @LenientInt var count: Int?
}

struct TipsDayRow: Decodable {
    @LenientString var date: String?
    @LenientDecimal var gross: Decimal?
    @LenientInt var count: Int?
}
