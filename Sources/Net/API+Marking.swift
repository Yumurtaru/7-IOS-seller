import Foundation

// ============================================================================
//  «Честный ЗНАК» на телефоне (круг В, п. 8) — ручки, которые сервер уже умеет
//  (routes/seller_marking.php). Контракт не менялся. Право — «Склад» (первый
//  сегмент пути marking). Вход в ГИС МТ и подпись документов — УКЭП в браузере
//  на компьютере, на телефоне их нет: только «Открыть в кабинете».
//  Ошибки ЧЗ сервер отдаёт не 401, а 409 crpt_auth / 429 crpt_rate / 502 / 504 —
//  текст сервера показываем как есть.
// ============================================================================

extension API {

    /// Страница кабинета «Честный ЗНАК» (вкладка: conn, check, codes, docs, kegs…).
    static func markingCabinetURL(tab: String) -> URL? {
        URL(string: API.base + "/seller/marking.php?tab=" + tab)
    }

    /// detailed: 403 (нет права «Склад») и 404 (старый сайт) экран показывает своими словами.
    func markingState() async throws -> MarkingStateResponse {
        try await getDetailed("api/seller/marking/state", as: MarkingStateResponse.self)
    }

    /// Проверка кодов: до 500 за раз. force — не брать сведения из кэша (5 минут).
    /// Код в хранилище попадает как «проверен, не принят в учёт» — повтор безопасен.
    func markingCheck(codes: [String], force: Bool) async throws -> MarkingCheckResponse {
        try await post("api/seller/marking/check", body: ["codes": codes, "force": force],
                       as: MarkingCheckResponse.self)
    }

    // ── Краны и кеги ─────────────────────────────────────────────────────────

    func markingTaps() async throws -> MarkingTapsResponse {
        try await getDetailed("api/seller/marking/taps", as: MarkingTapsResponse.self)
    }

    /// Новый кран. Ключ повтора: «Добавить» после обрыва не создаёт второй кран.
    func markingTapCreate(name: String) async throws -> MarkingTapSaveAck {
        try await postKeyed("api/seller/marking/taps", body: ["name": name], as: MarkingTapSaveAck.self)
    }

    func markingTapRename(id: Int, name: String) async throws -> MarkingTapSaveAck {
        try await put("api/seller/marking/taps/\(id)", body: ["name": name], as: MarkingTapSaveAck.self)
    }

    /// Убрать кран (на кране не должно быть кеги — иначе 422 с текстом).
    func markingTapDelete(id: Int) async throws {
        _ = try await delete("api/seller/marking/taps/\(id)", as: MarkingFlagAck.self)
    }

    /// «Кега закончилась» — снять с крана. Повтор безопасен (сервер).
    func markingKegFinish(id: Int) async throws {
        _ = try await post("api/seller/marking/kegs/\(id)/finish", as: MarkingFlagAck.self)
    }

    /// Черновик «Подключение кеги к крану» (CONNECT_TAP). Подписывают его УКЭП в кабинете.
    /// Сервер не задваивает: тот же кран, код и дата → тот же документ (existing=true).
    /// connectDate nil — «сегодня» по часам сервера; expiration nil — ЧЗ посчитает по карточке.
    func markingPutKeg(tapId: Int?, cis: String, connectDate: String?, expiration: String?) async throws -> MarkingDraftResponse {
        var item: [String: Any] = ["cis": cis]
        if let d = connectDate { item["connect_date"] = d }
        if let e = expiration { item["expiration_date"] = e }
        return try await postKeyed("api/seller/marking/documents",
                                   body: ["kind": "tap", "tap_id": tapId, "items": [item]],
                                   as: MarkingDraftResponse.self)
    }

    // ── Документы (только просмотр; подпись, отправка, отмена — в кабинете) ──

    /// group: queue | active | done | problem | all. По 40 на страницу.
    func markingDocs(group: String, page: Int) async throws -> MarkingDocsPage {
        try await getDetailed("api/seller/marking/documents",
                              query: ["group": group, "page": String(page), "per_page": "40"],
                              as: MarkingDocsPage.self)
    }

    /// «Обновить статус» документа, который проверяет ЧЗ. detailed — нужен код crpt_auth (409).
    func markingDocRefresh(id: Int) async throws -> MarkingDocRefresh {
        try await postDetailed("api/seller/marking/documents/\(id)/refresh", as: MarkingDocRefresh.self)
    }
}
