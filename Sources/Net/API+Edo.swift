import Foundation

// ============================================================================
//  ЭДО: входящие УПД/УКД — /api/seller/edo/* (routes/seller_edo.php).
//
//  Право раздела — «Склад» (StaffAccess: edo → warehouse). Ответ поставщику
//  (reply) — владелец или право «Проведение документов» (state.can_sign).
//  Все отказы — APIDetailedError (HTTP-статус, code, extras["code"]): 409
//  codes_unchecked / codes_mismatch (коды не сверены), 409 receipt_diff,
//  422 units_unconfirmed, 403 — нет права, 503 — таблицы ещё не созданы.
//  Подпись с телефона — только облачная (method = dss): подтверждение в
//  приложении оператора. Подпись в браузере (КриптоПро) здесь не делаем.
//  Контракт не меняется: только ручки, которые сервер уже отдаёт.
// ============================================================================

extension API {
    private static let edo = "api/seller/edo"

    func edoState() async throws -> EdoState {
        try await getDetailed(API.edo + "/state", as: EdoState.self)
    }

    /// Входящие. status — код статуса или пусто (все), q — номер, поставщик или ИНН.
    func edoDocuments(status: String, query: String, page: Int) async throws -> EdoList {
        var q: [String: String] = ["page": String(page), "per_page": "30"]
        if !status.isEmpty { q["status"] = status }
        let t = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { q["q"] = t }
        return try await getDetailed(API.edo + "/documents", query: q, as: EdoList.self)
    }

    func edoDocument(id: Int, retries: Int = 2) async throws -> EdoDetail {
        try await getDetailed(API.edo + "/documents/\(id)", as: EdoDetail.self, retries: retries)
    }

    /// «Обновить»: забрать входящие у оператора сейчас (до ~8 с на сервере).
    func edoSync() async throws -> EdoSyncResult {
        try await postDetailedLong(API.edo + "/sync", as: EdoSyncResult.self)
    }

    /// «Обновить статус»: спросить оператора. Ответ — карточка документа.
    func edoRefresh(id: Int) async throws -> EdoDetail {
        try await postDetailed(API.edo + "/documents/\(id)/refresh", as: EdoDetail.self)
    }

    func edoAutomap(id: Int) async throws -> EdoAutomapResult {
        try await postDetailed(API.edo + "/documents/\(id)/automap", as: EdoAutomapResult.self)
    }

    /// Сопоставить строку. factor — строка с точкой ("1", "12", "0.5"); remember — запомнить для поставщика.
    /// «Подтвердить ×K» — тот же вызов с прежними kind / id / factor.
    func edoMap(id: Int, lineId: Int, kind: String, itemId: Int, factor: String, remember: Bool) async throws {
        _ = try await putDetailed(API.edo + "/documents/\(id)/lines/\(lineId)/map",
                                  body: ["kind": kind, "id": itemId, "factor": factor, "remember": remember],
                                  as: EmptyData.self)
    }

    /// Снять сопоставление: kind = null (JSON null, не пропуск поля).
    func edoUnmap(id: Int, lineId: Int) async throws {
        _ = try await putDetailed(API.edo + "/documents/\(id)/lines/\(lineId)/map",
                                  body: ["kind": NSNull()], as: EmptyData.self)
    }

    /// Пропустить строку (не приходовать) или вернуть её.
    func edoSkipLine(id: Int, lineId: Int, skipped: Bool) async throws {
        _ = try await putDetailed(API.edo + "/documents/\(id)/lines/\(lineId)",
                                  body: ["skipped": skipped], as: EmptyData.self)
    }

    func edoCandidates(id: Int, lineId: Int, query: String) async throws -> [EdoCandidate] {
        try await getDetailed(API.edo + "/documents/\(id)/lines/\(lineId)/candidates",
                              query: ["q": query], as: EdoCandidates.self, retries: 0).items
    }

    /// priceBasis: gross (с НДС) | net (без НДС).
    func edoReceiptPreview(id: Int, priceBasis: String) async throws -> EdoPreview {
        try await getDetailed(API.edo + "/documents/\(id)/receipt-preview",
                              query: ["price_basis": priceBasis], as: EdoPreview.self)
    }

    /// Приход на склад. Сервер поддерживает Idempotency-Key (edo.receipt): повтор того же
    /// «Оприходовать» после обрыва уходит с тем же ключом (ключи формы) и второй приход не создаёт.
    func edoReceipt(id: Int, warehouseId: Int, priceBasis: String, post: Bool, skipUnmapped: Bool,
                    acceptDiff: Bool, keys: IdempotencyKeys) async throws -> EdoReceiptAck {
        var body: [String: Any?] = [
            "price_basis": priceBasis,
            "post": post,
            "skip_unmapped": skipUnmapped,
            "accept_diff": acceptDiff,
        ]
        if warehouseId > 0 { body["warehouse_id"] = warehouseId }
        return try await postKeyed(API.edo + "/documents/\(id)/receipt", body: body, as: EdoReceiptAck.self,
                                   detailed: true, keys: keys)
    }

    /// Сверка кодов: пачка отсканированных кодов (как прочитаны). Повтор той же пачки безвреден —
    /// уже отмеченный код сервер считает повтором.
    func edoScan(id: Int, codes: [String]) async throws -> EdoScanResult {
        try await postDetailed(API.edo + "/documents/\(id)/scan", body: ["codes": codes], as: EdoScanResult.self)
    }

    /// «Сбросить сверку»: снять все отметки и забыть лишние коды.
    func edoScanReset(id: Int) async throws -> EdoScanResult {
        try await postDetailed(API.edo + "/documents/\(id)/scan", body: ["codes": [String](), "reset": true],
                               as: EdoScanResult.self)
    }

    func edoCodeDiffs(id: Int) async throws -> EdoCodeDiffs {
        try await getDetailed(API.edo + "/documents/\(id)/code-diffs", as: EdoCodeDiffs.self, retries: 0)
    }

    /// Ответ поставщику облачной подписью. action: accept | reject. Повторное нажатие, пока
    /// ответ в работе, сервер не задваивает — возвращает ту же заявку (reused).
    /// confirmCodes — осознанное «Всё равно подписать» после 409 codes_unchecked / codes_mismatch.
    func edoReply(id: Int, action: String, comment: String, confirmCodes: Bool) async throws -> EdoReplyAck {
        var body: [String: Any?] = ["action": action, "method": "dss", "comment": comment]
        if confirmCodes { body["confirm_codes"] = true }
        return try await postDetailed(API.edo + "/documents/\(id)/reply", body: body, as: EdoReplyAck.self)
    }

    /// Состояние ответа (каждый запрос продвигает опрос облачной подписи). Для опроса — без повторов.
    func edoAction(id: Int) async throws -> EdoAction? {
        try await getDetailed(API.edo + "/actions/\(id)", as: EdoActionEnvelope.self, retries: 0).action
    }

    /// Отмена работает только для prepared/signing; в других состояниях сервер вернёт текущее — его и отдаём.
    func edoCancelAction(id: Int) async throws -> EdoAction? {
        try await postDetailed(API.edo + "/actions/\(id)/cancel", as: EdoActionEnvelope.self).action
    }
}
