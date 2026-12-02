import Foundation

// ============================================================================
//  Круг В (п. 11, 16): журнал чеков, удалённые из чеков, разборы отклонений,
//  табель и чаевые. Только ручки, которые сервер уже отдаёт (контракт не менялся).
//  Права (core/StaffAccess.php): check-journal, check-voids, theft-analytics —
//  «Безопасность» (security); staff/* — «Сотрудники» (employees); tips/* —
//  «Финансы» (finance). Без права — 403, на старом сервере — 404/405.
//  Чтение — через getDetailed (статус нужен, чтобы отличить «нет права» и
//  «старый сервер» от обрыва).
// ============================================================================

extension API {
    /// GET /api/seller/check-journal — from/to (ГГГГ-ММ-ДД, не длиннее 92 дней), cashier, register,
    /// status, only_cuts=1, risk=1, product, min_sum, page, limit.
    func checkJournal(_ query: [String: String]) async throws -> CJListResponse {
        try await getDetailed("api/seller/check-journal", query: query, as: CJListResponse.self)
    }

    /// GET /api/seller/check-voids — те же параметры + reason (вместо status/only_cuts).
    func checkVoids(_ query: [String: String]) async throws -> CJListResponse {
        try await getDetailed("api/seller/check-voids", query: query, as: CJListResponse.self)
    }

    /// GET /api/seller/check-journal/{check_key} — шаги «было / стало», заказ. Ключ — 32 hex.
    func checkJournalCard(key: String) async throws -> CJCard {
        try await getDetailed("api/seller/check-journal/" + key, as: CJCard.self)
    }

    /// GET /api/seller/theft-analytics/cases — period=… или from/to, status (open | new | in_work | …), cashier.
    func theftCases(_ query: [String: String]) async throws -> TheftCasesList {
        try await getDetailed("api/seller/theft-analytics/cases", query: query, as: TheftCasesList.self)
    }

    /// GET /api/seller/theft-analytics/cases/{key} — разбор и история.
    func theftCase(key: String) async throws -> TheftCaseDetail {
        try await getDetailed("api/seller/theft-analytics/cases/" + Self.theftKeyPath(key), as: TheftCaseDetail.self)
    }

    /// PUT /api/seller/theft-analytics/cases/{key} — {status, assignee_user_id, damage, note, snapshot}.
    /// Значения абсолютные (как в кабинете): повтор того же запроса после обрыва ничего не задваивает.
    /// 422 — текст и поля сервера (переход статуса, «Опишите нарушение…»), 503 — разборы недоступны.
    func saveTheftCase(key: String, body: [String: Any?]) async throws -> TheftCaseDetail {
        try await putDetailed("api/seller/theft-analytics/cases/" + Self.theftKeyPath(key), body: body, as: TheftCaseDetail.self)
    }

    /// GET /api/seller/staff/timesheet?from&to — табель (не длиннее 93 дней).
    func staffTimesheet(from: String, to: String) async throws -> HRTimesheet {
        try await getDetailed("api/seller/staff/timesheet", query: ["from": from, "to": to], as: HRTimesheet.self)
    }

    /// GET /api/seller/tips/report?from&to — чаевые по сотрудникам и по дням.
    func tipsReport(from: String, to: String) async throws -> TipsReport {
        try await getDetailed("api/seller/tips/report", query: ["from": from, "to": to], as: TipsReport.self)
    }

    /// Ключ разбора («big_refund:o12:2026-11-30:…») в путь — как encodeURIComponent кабинета
    /// (сервер делает rawurldecode).
    static func theftKeyPath(_ key: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-_.")
        return key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
    }
}

/// Итог чтения для экранов круга В: текст отказа уже человеческий.
enum CJResult<T> {
    case ok(T)
    case failed(String)
    case cancelled
}

enum CJFetch {
    /// permission — название права для текста 403 («Безопасность», «Сотрудники», «Финансы»).
    static func run<T>(permission: String, _ op: () async throws -> T) async -> CJResult<T> {
        do {
            return .ok(try await op())
        } catch is CancellationError {
            return .cancelled
        } catch let e as APIDetailedError {
            return .failed(text(e, permission: permission))
        } catch {
            return .failed(API.userText(error))
        }
    }

    static func text(_ e: APIDetailedError, permission: String) -> String {
        if e.status == 403 { return "Нет права «\(permission)» — попросите владельца открыть доступ." }
        // Старый сервер: ручки нет (405 / no_route / 404 без JSON).
        if API.isNoRoute(e) || (e.status == 404 && e.code == nil && e.serverError == nil) {
            return "Раздел появится после обновления сайта."
        }
        return e.message
    }
}
