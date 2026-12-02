import Foundation

// ============================================================================
//  Круг Б (02.12.2026) — ручки, которые сервер уже умеет, а приложение не звало.
//  Контракт не менялся. Тексты отказов сервера показываем как есть.
// ============================================================================

extension API {

    // ── Склад: второй подписант, фото накладной ──────────────────────────────

    /// Кто может подписать документ PIN-ом (работающие сотрудники с PIN, кроме автора).
    func documentSigners(id: Int) async throws -> [StockDocSigner] {
        try await get("api/seller/stock-documents/\(id)/signers", as: [StockDocSigner].self)
    }

    /// Тело подписи второго сотрудника: {confirm: {employee_id, pin}}.
    static func signerConfirm(employeeId: Int, pin: String) -> [String: Any] {
        ["employee_id": employeeId, "pin": pin]
    }

    /// Проведение черновика с подписью второго сотрудника. Тело другое — и ключ повтора другой
    /// (postKeyed берёт ключ по отпечатку тела), прежний ключ «Провести» не переиспользуется.
    /// detailed — нужен код отказа (pin_invalid, second_signer_required, 429 с паузой).
    func postDocumentSigned(id: Int, confirm: [String: Any]) async throws -> DocPostAck {
        try await postKeyed("api/seller/stock-documents/\(id)/post", body: ["confirm": confirm],
                            as: DocPostAck.self, detailed: true)
    }

    /// «Провести» с кодом отказа (409 second_signer_required → лист подписи).
    func postDocumentDetailed(id: Int) async throws -> DocPostAck {
        try await postKeyed("api/seller/stock-documents/\(id)/post", as: DocPostAck.self, detailed: true)
    }

    /// Пересчёт черновика (паритет с Android): PUT черновика заменяет ВСЕ строки — шлём каждую строку
    /// целиком (kind, id, имя, ед., артикул, ШК, план, факт, цена, причина, срок, розница, counted).
    func saveDraftItems(docId: Int, items: [[String: Any]]) async throws {
        _ = try await putDetailed("api/seller/stock-documents/\(docId)", body: ["items": items], as: Phase2BoolAck.self)
    }

    /// Фото бумажной накладной к документу (multipart, поле photo). Сервер сам перекодирует картинку.
    func uploadDocumentPhoto(docId: Int, jpeg: Data) async throws -> StockDocPhoto {
        try await upload("api/seller/stock-documents/\(docId)/photos", field: "photo", filename: "invoice.jpg",
                         mime: "image/jpeg", fileData: jpeg, as: StockDocPhoto.self)
    }

    func deleteDocumentPhoto(docId: Int, photoId: Int) async throws {
        _ = try await delete("api/seller/stock-documents/\(docId)/photos/\(photoId)", as: KCFlagAck.self)
    }

    // ── Свои курьеры ─────────────────────────────────────────────────────────

    func courierFeeSettings() async throws -> CourierFeeSettings {
        try await get("api/v1/seller/couriers/settings", as: CourierFeeSettings.self)
    }

    /// Ставка за доставленный заказ. Только владелец или «Финансы» (иначе 403 с текстом).
    func saveCourierFee(_ fee: Decimal) async throws -> CourierFeeSettings {
        try await put("api/v1/seller/couriers/settings", body: ["fee_per_order": "\(fee)"], as: CourierFeeSettings.self)
    }

    /// expected — сумма, которую продавец видел в окне (круг И): изменилась — 409 amount_changed + errors.current_amount.
    /// nil — ключ не уходит, как раньше. Отказ приходит APIDetailedError.
    func settleCourierTips(courierId: Int, expected: Decimal? = nil) async throws -> CourierTipsSettleAck {
        var body: [String: Any?] = [:]
        if let e = expected, e > 0 { body["expected_amount"] = "\(e)" }
        return try await postDetailed("api/v1/seller/couriers/\(courierId)/tips-settle", body: body, as: CourierTipsSettleAck.self)
    }

    func courierHandovers() async throws -> [CourierHandover] {
        try await get("api/v1/seller/courier-handovers", as: [CourierHandover].self)
    }

    /// Принять наличные: taken — сколько реально сдал (по умолчанию сервер берёт заявленное).
    func confirmCourierHandover(id: Int, taken: Decimal?) async throws -> CourierHandoverConfirmAck {
        var body: [String: Any?] = [:]
        if let t = taken { body["taken"] = "\(t)" }
        return try await post("api/v1/seller/courier-handovers/\(id)/confirm", body: body, as: CourierHandoverConfirmAck.self)
    }

    func rejectCourierHandover(id: Int, note: String) async throws {
        _ = try await post("api/v1/seller/courier-handovers/\(id)/reject", body: ["note": note], as: KCFlagAck.self)
    }

    /// Снять своего курьера с активного заказа (заказ вернётся в «Готов»).
    func releaseOrderCourier(orderId: Int) async throws {
        _ = try await post("api/v1/seller/orders/\(orderId)/courier/release", as: KCFlagAck.self)
    }

    // ── Остаток порций ───────────────────────────────────────────────────────

    func stopPortions() async throws -> [StopPortion] {
        try await get("api/seller/stop-list/portions", as: [StopPortion].self)
    }

    /// qtyLeft nil — убрать счётчик («Без счётчика»); 0 — блюдо уходит в стоп.
    func setProductPortions(productId: Int, qtyLeft: Int?) async throws -> StopPortionAck {
        let v: Any = qtyLeft.map { $0 as Any } ?? NSNull()
        return try await put("api/seller/products/\(productId)/portions", body: ["qty_left": v], as: StopPortionAck.self)
    }

    // ── Депозит брони ────────────────────────────────────────────────────────

    func reservationDepositLink(id: Int) async throws -> ReservationDepositLink {
        try await post("api/seller/reservations/\(id)/deposit/link", as: ReservationDepositLink.self)
    }

    /// Ручной возврат депозита гостю по СБП (право «Отмена заказов»).
    func reservationDepositRefund(id: Int) async throws -> ReservationDepositRefund {
        try await post("api/seller/reservations/\(id)/deposit/refund", as: ReservationDepositRefund.self)
    }

    // ── Кассы (только чтение) ────────────────────────────────────────────────

    func kassaRegisters() async throws -> KassaRegistersPage {
        try await get("api/seller/pos/registers", as: KassaRegistersPage.self)
    }

    func kassaShifts(page: Int) async throws -> KassaShiftsPage {
        try await get("api/seller/pos/shifts", query: ["page": String(page)], as: KassaShiftsPage.self)
    }

    // ── Кешбэк ───────────────────────────────────────────────────────────────

    func awardOrderCashback(orderId: Int) async throws -> OrderCashbackAward {
        try await post("api/seller/orders/\(orderId)/award-cashback", as: OrderCashbackAward.self)
    }

    func missedCashback() async throws -> MissedCashbackSummary {
        try await get("api/seller/loyalty/missed-cashback", as: MissedCashbackSummary.self)
    }

    func awardMissedCashback() async throws -> MissedCashbackAward {
        try await post("api/seller/loyalty/award-missed", as: MissedCashbackAward.self)
    }

    // ── Движение товара ──────────────────────────────────────────────────────

    func productMoves(productId: Int, page: Int) async throws -> ProductMovesPage {
        try await get("api/seller/product-history",
                      query: ["product_id": String(productId), "page": String(page), "limit": "50"],
                      as: ProductMovesPage.self)
    }
}

extension API {
    /// Текст отказа в листе подписи (как на Android): ответа нет — подпись могла пройти.
    static func signerFailText(_ error: Error) -> String {
        if let e = error as? APIError, e.kcOutcomeUnknown {
            return "\(e.localizedDescription). Подпись могла пройти — нажмите «Подписать и провести» ещё раз, ничего не меняя."
        }
        if let e = error as? APIDetailedError, e.status >= 500 {
            return "\(e.message). Подпись могла пройти — нажмите «Подписать и провести» ещё раз, ничего не меняя."
        }
        return error.localizedDescription
    }
}

extension APIDetailedError {
    /// Код отказа: верхний code конверта или errors.error_code (Response::error(…, ['error_code' => …])).
    var kcCode: String? {
        if let c = code, !c.isEmpty { return c }
        return extras["error_code"]
    }

    /// Нужна подпись второго сотрудника (К-71): показать лист подписи.
    var needsSecondSigner: Bool { status == 409 && kcCode == "second_signer_required" }
}

extension APIError {
    /// Круг Б (аудит ошибок №7): ответ на запрос записи не пришёл (обрыв, таймаут, 5xx) —
    /// запись могла создаться. Повторное «Сохранить» без проверки дало бы дубль.
    var kcOutcomeUnknown: Bool {
        switch self {
        case .network, .timeout: return true
        case .http(let c): return c >= 500
        default: return false
        }
    }
}
