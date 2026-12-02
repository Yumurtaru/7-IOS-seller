import Foundation

// ============================================================================
//  Круг Б (02.12.2026) — паритет продавца с кабинетом: ответы ручек, которые
//  сервер уже отдаёт (контракт не менялся). Деньги — Decimal (сервер шлёт и
//  строками "0.00", и числами), целые — LenientInt, флаги — LenientBool.
// ============================================================================

/// Пустой элемент массива любого вида: разбирать не нужно, нужно только посчитать.
struct KCSkipValue: Decodable {
    init(from decoder: Decoder) throws {}
}

// ── Свои курьеры: ставка, чаевые, сдача наличных, снять с заказа ─────────────

/// GET|PUT /api/v1/seller/couriers/settings → {fee_per_order, available}.
struct CourierFeeSettings: Decodable {
    @LenientDecimal var feePerOrder: Decimal?
    @LenientBool var available: Bool?
    enum CodingKeys: String, CodingKey {
        case available
        case feePerOrder = "fee_per_order"
    }
}

/// POST /api/v1/seller/couriers/{id}/tips-settle → {settled, amount, orders}.
struct CourierTipsSettleAck: Decodable {
    @LenientBool var settled: Bool?
    @LenientDecimal var amount: Decimal?
    @LenientInt var orders: Int?
}

/// GET /api/v1/seller/courier-handovers — заявки курьеров на сдачу наличных (pending).
struct CourierHandover: Decodable, Identifiable {
    @LenientInt var handoverId: Int?
    @LenientInt var courierId: Int?
    @LenientDecimal var amountDeclared: Decimal?
    let createdAt: String?
    let courier: String?
    let phone: String?
    /// Заказы заявки: состав разный (номера или объекты) — нужен только счёт.
    let ordersCount: Int

    var id: Int { handoverId ?? 0 }

    enum CodingKeys: String, CodingKey {
        case courier, phone, orders
        case handoverId = "id"
        case courierId = "courier_id"
        case amountDeclared = "amount_declared"
        case createdAt = "created_at"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        _handoverId = try c.decode(LenientInt.self, forKey: .handoverId)
        _courierId = try c.decode(LenientInt.self, forKey: .courierId)
        _amountDeclared = try c.decode(LenientDecimal.self, forKey: .amountDeclared)
        createdAt = try? c.decodeIfPresent(String.self, forKey: .createdAt)
        courier = try? c.decodeIfPresent(String.self, forKey: .courier)
        phone = try? c.decodeIfPresent(String.self, forKey: .phone)
        ordersCount = ((try? c.decodeIfPresent([KCSkipValue].self, forKey: .orders)) ?? nil)?.count ?? 0
    }
}

/// POST /api/v1/seller/courier-handovers/{id}/confirm → {confirmed, taken, orders_settled, left_unallocated}.
struct CourierHandoverConfirmAck: Decodable {
    @LenientBool var confirmed: Bool?
    @LenientDecimal var taken: Decimal?
}

/// Ответы-флаги: {rejected}/{released}/{deleted}/{awarded}… Поля разные — читаем те, что нужны.
struct KCFlagAck: Decodable {
    @LenientBool var rejected: Bool?
    @LenientBool var released: Bool?
    @LenientBool var deleted: Bool?
}

// ── Остаток порций (стоп-лист) ───────────────────────────────────────────────

/// GET /api/seller/stop-list/portions → [{product_id, name, qty_left}].
struct StopPortion: Decodable, Identifiable {
    @LenientInt var productId: Int?
    let name: String?
    @LenientInt var qtyLeft: Int?
    var id: Int { productId ?? 0 }
    enum CodingKeys: String, CodingKey {
        case name
        case productId = "product_id"
        case qtyLeft = "qty_left"
    }
}

/// PUT /api/seller/products/{id}/portions → {id, qty_left (int|null), stopped}.
struct StopPortionAck: Decodable {
    @LenientInt var qtyLeft: Int?
    @LenientBool var stopped: Bool?
    enum CodingKeys: String, CodingKey {
        case stopped
        case qtyLeft = "qty_left"
    }
}

// ── Депозит брони ────────────────────────────────────────────────────────────

/// POST /api/seller/reservations/{id}/deposit/link → {reservation_id, url, qr_payload, amount, status}.
struct ReservationDepositLink: Decodable {
    let url: String?
    @LenientDecimal var amount: Decimal?
    let status: String?
}

/// POST /api/seller/reservations/{id}/deposit/refund → {status: "refunded", refund_id, refund_status}.
struct ReservationDepositRefund: Decodable {
    let status: String?
}

// ── Кассы (только чтение) ────────────────────────────────────────────────────

/// GET /api/seller/pos/registers → {items, warnings, remote_enabled}.
struct KassaRegistersPage: Decodable {
    let items: [KassaRegister]?
    let warnings: [KassaWarning]?
}

struct KassaRegister: Decodable, Identifiable {
    @LenientInt var registerId: Int?
    @LenientInt var number: Int?
    let name: String?
    let status: String?
    @LenientBool var online: Bool?
    let lastSeen: String?
    let appVersion: String?
    @LenientBool var shiftOpen: Bool?
    @LenientDecimal var todaySales: Decimal?
    @LenientInt var todayReceipts: Int?
    @LenientBool var deviceClash: Bool?
    var id: Int { registerId ?? 0 }
    enum CodingKeys: String, CodingKey {
        case number, name, status, online
        case registerId = "id"
        case lastSeen = "last_seen"
        case appVersion = "app_version"
        case shiftOpen = "shift_open"
        case todaySales = "today_sales"
        case todayReceipts = "today_receipts"
        case deviceClash = "device_clash"
    }
}

/// Предупреждение по кассам: device_clash (один код на двух ПК) / same_fn (один ФН у нескольких касс).
struct KassaWarning: Decodable {
    let code: String?
    let numbers: [LenientInt]?
    let fnNumber: String?
    enum CodingKeys: String, CodingKey {
        case code, numbers
        case fnNumber = "fn_number"
    }

    var text: String {
        let nums = (numbers ?? []).compactMap { $0.wrappedValue }.map { "№\($0)" }.joined(separator: ", ")
        switch code {
        case "device_clash": return "Касса \(nums): код кассы совпадает с другим компьютером"
        case "same_fn": return "Кассы \(nums): один и тот же фискальный накопитель"
        default: return code ?? ""
        }
    }
}

/// GET /api/seller/pos/shifts → {items, total, page, per_page, pages}.
struct KassaShiftsPage: Decodable {
    let items: [KassaShift]?
    @LenientInt var page: Int?
    @LenientInt var pages: Int?
}

struct KassaShift: Decodable, Identifiable {
    @LenientInt var shiftId: Int?
    @LenientInt var registerNumber: Int?
    let registerName: String?
    let openedAt: String?
    let closedAt: String?
    let cashier: String?
    @LenientInt var receipts: Int?
    @LenientDecimal var cashSales: Decimal?
    @LenientDecimal var cardSales: Decimal?
    @LenientDecimal var refunds: Decimal?
    @LenientDecimal var expectedCash: Decimal?
    @LenientDecimal var countedCash: Decimal?
    @LenientDecimal var diff: Decimal?
    @LenientDecimal var revenue: Decimal?
    var id: Int { shiftId ?? 0 }
    enum CodingKeys: String, CodingKey {
        case cashier, receipts, refunds, diff, revenue
        case shiftId = "id"
        case registerNumber = "register_number"
        case registerName = "register_name"
        case openedAt = "opened_at"
        case closedAt = "closed_at"
        case cashSales = "cash_sales"
        case cardSales = "card_sales"
        case expectedCash = "expected_cash"
        case countedCash = "counted_cash"
    }
}

// ── Кешбэк ───────────────────────────────────────────────────────────────────

/// Блок cashback карточки заказа (Loyalty::cashbackBlock). Разбор мягкий: блок не должен ронять заказ.
struct OrderCashbackBlock: Decodable {
    var status: String?           // given | pending | not_given
    var amount: Decimal?
    var reasonCode: String?
    var reasonText: String?
    var dueAt: String?
    var canAward: Bool?

    enum CodingKeys: String, CodingKey {
        case status, amount
        case reasonCode = "reason_code"
        case reasonText = "reason_text"
        case dueAt = "due_at"
        case canAward = "can_award"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        status = try? c.decodeIfPresent(String.self, forKey: .status)
        amount = (try? c.decode(LenientDecimal.self, forKey: .amount))?.wrappedValue
        reasonCode = try? c.decodeIfPresent(String.self, forKey: .reasonCode)
        reasonText = try? c.decodeIfPresent(String.self, forKey: .reasonText)
        dueAt = try? c.decodeIfPresent(String.self, forKey: .dueAt)
        canAward = (try? c.decode(LenientBool.self, forKey: .canAward))?.wrappedValue
    }

    /// «начислен 120 ₽» / «будет начислен 05.12» / «ещё не начислен» / «не начислен» — как в кабинете.
    var headline: String {
        switch status {
        case "given": return "начислен \(Money.rub(amount ?? 0))"
        case "pending":
            if let d = dueAt, d.count >= 10 {
                let chars = Array(d)
                return "будет начислен \(String(chars[8...9])).\(String(chars[5...6]))"
            }
            return "ещё не начислен"
        default: return "не начислен"
        }
    }
}

/// POST /api/seller/orders/{id}/award-cashback → {awarded, cashback}.
struct OrderCashbackAward: Decodable {
    @LenientBool var awarded: Bool?
    let cashback: OrderCashbackBlock?
}

/// GET /api/seller/loyalty/missed-cashback → {days, blocked, reasons{code:n}, fixable, fixable_sum}.
struct MissedCashbackSummary: Decodable {
    @LenientInt var days: Int?
    @LenientInt var blocked: Int?
    @LenientInt var fixable: Int?
    @LenientDecimal var fixableSum: Decimal?
    let reasons: [String: LenientInt]?
    enum CodingKeys: String, CodingKey {
        case days, blocked, fixable, reasons
        case fixableSum = "fixable_sum"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        _days = try c.decode(LenientInt.self, forKey: .days)
        _blocked = try c.decode(LenientInt.self, forKey: .blocked)
        _fixable = try c.decode(LenientInt.self, forKey: .fixable)
        _fixableSum = try c.decode(LenientDecimal.self, forKey: .fixableSum)
        // Пустой словарь PHP приходит массивом [] — тогда причин нет.
        reasons = (try? c.decodeIfPresent([String: LenientInt].self, forKey: .reasons)) ?? nil
    }

    func reasonCount(_ code: String) -> Int { reasons?[code]?.wrappedValue ?? 0 }
}

/// POST /api/seller/loyalty/award-missed → {awarded, sum, skipped}.
struct MissedCashbackAward: Decodable {
    @LenientInt var awarded: Int?
    @LenientDecimal var sum: Decimal?
    @LenientInt var skipped: Int?
}

// ── Движение товара ──────────────────────────────────────────────────────────

/// GET /api/seller/product-history?product_id=… → {items, page, limit, has_more, period, summary, product}.
struct ProductMovesPage: Decodable {
    let items: [ProductMoveRow]?
    @LenientBool var hasMore: Bool?
    let product: ProductMovesCard?
    enum CodingKeys: String, CodingKey {
        case items, product
        case hasMore = "has_more"
    }
}

struct ProductMovesCard: Decodable {
    let name: String?
    @LenientDecimal var stockQty: Decimal?
    let unit: String?
    @LenientBool var deleted: Bool?
    enum CodingKeys: String, CodingKey {
        case name, unit, deleted
        case stockQty = "stock_qty"
    }
}

struct ProductMoveDoc: Decodable {
    let typeLabel: String?
    let number: String?
    enum CodingKeys: String, CodingKey {
        case number
        case typeLabel = "type_label"
    }
}

struct ProductMoveChange: Decodable {
    let label: String?
    @LenientString var before: String?
    @LenientString var after: String?
}

struct ProductMoveRow: Decodable, Identifiable {
    var id = UUID()
    let at: String?
    let kind: String?
    let kindLabel: String?
    @LenientDecimal var qty: Decimal?
    let unit: String?
    @LenientDecimal var balanceAfter: Decimal?
    @LenientDecimal var amount: Decimal?
    @LenientInt var orderNumber: Int?
    let document: ProductMoveDoc?
    let warehouse: String?
    let actorName: String?
    let channel: String?
    let note: String?
    let changes: [ProductMoveChange]?

    enum CodingKeys: String, CodingKey {
        case at, kind, qty, unit, amount, document, warehouse, channel, note, changes
        case kindLabel = "kind_label"
        case balanceAfter = "balance_after"
        case orderNumber = "order_number"
        case actorName = "actor_name"
    }
}
