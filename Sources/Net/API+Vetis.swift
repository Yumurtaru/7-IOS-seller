import Foundation

// ============================================================================
//  Круг В: «Меркурий (ВСД)» — routes/seller_vetis.php. Право раздела — «Склад»
//  (StaffAccess: сегмент «vetis» → warehouse). Подключение, площадки, правила
//  автогашения и сопоставление — в кабинете (браузер), здесь: входящие ВСД,
//  гашение при приёмке и черновик прихода.
//
//  Ошибки — APIDetailedError (статус нужен экрану: 403 — нет права, 404/405 —
//  старый сервер, 503 — модуль не включён). Ключ повтора эти маршруты не читают:
//  от двойного гашения и второго прихода защищает сам сервер (атомарный захват
//  строки vetis_docs: повтор отвечает «Уже отправлено в ВетИС» / «Приход уже создан»).
//  Гашение и «Обновить» сервер доводит до ответа ВетИС до 7–8 с — ждём до 90 с.
// ============================================================================

extension API {

    /// Сводка: подключение, счётчики, площадки, жив ли фоновый опрос.
    func vetisState() async throws -> VetisState {
        try await getDetailed("api/seller/vetis/state", as: VetisState.self)
    }

    /// Входящие ВСД. tab: pending | error | done | all; q — продукция, поставщик, ТТН, партия, номер ТС.
    func vetisDocs(tab: String, query: String, limit: Int = 200) async throws -> VetisDocsPage {
        var q: [String: String] = ["tab": tab, "limit": String(limit)]
        let t = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { q["q"] = String(t.prefix(80)) }
        return try await getDetailed("api/seller/vetis/docs", query: q, as: VetisDocsPage.self)
    }

    /// Карточка ВСД: детали, операции с ВетИС, сопоставление.
    func vetisDoc(id: Int) async throws -> VetisDoc {
        try await getDetailed("api/seller/vetis/docs/\(id)", as: VetisDoc.self)
    }

    /// Гашение: принять всё / частично / вернуть всё (одним ВСД, списком или всей ТТН).
    func vetisClear(_ req: VetisClearRequest) async throws -> VetisClearResult {
        try await postDetailedLong("api/seller/vetis/docs/clear", body: req.body, as: VetisClearResult.self)
    }

    /// Черновик прихода на склад из ВСД (цены вводятся в документе).
    func vetisReceipt(docIds: [Int], skipUnmapped: Bool) async throws -> VetisReceiptResult {
        try await postDetailed("api/seller/vetis/docs/receipt",
                               body: ["doc_ids": docIds, "skip_unmapped": skipUnmapped],
                               as: VetisReceiptResult.self)
    }

    /// «Обновить из Меркурия» — запросить новые ВСД сейчас (без журнала склада).
    func vetisSync() async throws -> VetisSyncResult {
        try await postDetailedLong("api/seller/vetis/sync", body: ["stock": false], as: VetisSyncResult.self)
    }
}
