import Foundation

// ============================================================================
//  API+City.swift — «Лента города» от имени заведения (routes/seller_feed.php).
//  Право сотрудника — «Акции» (promotions). Конверт кабинета {ok, data, error};
//  код отказа сервер кладёт в errors.code (APIDetailedError.extras["code"]).
// ============================================================================

/// Разбор отказов раздела.
enum CityErr {
    static let disabledText = "Лента города выключена администратором"

    static func code(_ error: Error) -> String? {
        if let e = error as? APIDetailedError { return e.extras["code"] ?? e.code }
        return nil
    }

    /// feature_disabled — всегда; голый 404 — только там, где other404 == true
    /// (загрузка статистики и списка: у старого сервера ручки нет).
    static func isDisabled(_ error: Error, any404: Bool) -> Bool {
        if code(error) == "feature_disabled" { return true }
        if any404, let e = error as? APIDetailedError, e.status == 404 { return true }
        return false
    }

    static func needsRules(_ error: Error) -> Bool {
        code(error) == "rules_not_accepted"
    }

    static func text(_ error: Error) -> String {
        if isDisabled(error, any404: false) { return disabledText }
        return error.localizedDescription
    }
}

/// Круг Б (аудит ошибок №1): client_id поста/комментария — сервер (CityFeed::parseClientId) по нему
/// не создаёт дубль, если ответ на «Опубликовать» потерялся и человек нажал ещё раз. Один id на
/// одно и то же содержимое попытки: повтор без правок — тот же id; поменяли текст — новый; после
/// успеха — забываем (следующая публикация — новая запись).
struct CityAttemptId {
    private var lastPrint: String?
    private var value: String?

    mutating func id(for fingerprint: String) -> String {
        if let v = value, lastPrint == fingerprint { return v }
        let v = UUID().uuidString.lowercased()
        lastPrint = fingerprint
        value = v
        return v
    }

    mutating func reset() { lastPrint = nil; value = nil }

    /// Отпечаток тела запроса: ключи по алфавиту (порядок словаря от раза к разу не гарантирован).
    static func fingerprint(_ body: [String: Any?]) -> String {
        let clean = body.compactMapValues { $0 }
        guard let d = try? JSONSerialization.data(withJSONObject: clean, options: [.sortedKeys]) else { return "" }
        return String(data: d, encoding: .utf8) ?? ""
    }
}

extension API {
    func cityStats() async throws -> CityStats {
        try await getDetailed("api/seller/feed/stats", as: CityStats.self)
    }

    func cityPosts(cursor: String?) async throws -> CityPostsPage {
        var q: [String: String] = ["limit": "20"]
        if let c = cursor, !c.isEmpty { q["cursor"] = c }
        return try await getDetailed("api/seller/feed/posts", query: q, as: CityPostsPage.self)
    }

    func createCityPost(body: [String: Any?]) async throws -> CityPostBox {
        try await postDetailed("api/seller/feed/posts", body: body, as: CityPostBox.self)
    }

    func updateCityPost(id: Int, body: [String: Any?]) async throws -> CityPostBox {
        try await putDetailed("api/seller/feed/posts/\(id)", body: body, as: CityPostBox.self)
    }

    func deleteCityPost(id: Int) async throws {
        _ = try await delete("api/seller/feed/posts/\(id)", as: Phase2BoolAck.self)
    }

    func cityComments(postId: Int, cursor: String?, parentId: Int? = nil) async throws -> CityCommentsPage {
        var q: [String: String] = [:]
        if let p = parentId, p > 0 { q["parent_id"] = String(p) }
        if let c = cursor, !c.isEmpty { q["cursor"] = c }
        return try await getDetailed("api/seller/feed/posts/\(postId)/comments", query: q, as: CityCommentsPage.self)
    }

    func replyCityComment(postId: Int, text: String, parentId: Int?, clientId: String? = nil) async throws -> CityCommentBox {
        var body: [String: Any?] = ["text": text]
        if let p = parentId, p > 0 { body["parent_id"] = p }
        if let c = clientId, !c.isEmpty { body["client_id"] = c }
        return try await postDetailed("api/seller/feed/posts/\(postId)/comments", body: body, as: CityCommentBox.self)
    }

    func deleteCityComment(id: Int) async throws {
        _ = try await delete("api/seller/feed/comments/\(id)", as: Phase2BoolAck.self)
    }

    /// Фото уже сжато в JPEG (см. CityPhotoPrep).
    func uploadCityPhoto(jpeg: Data) async throws -> CityPhotoBox {
        try await upload("api/seller/feed/photos", field: "photo", filename: "photo.jpg",
                         mime: "image/jpeg", fileData: jpeg, as: CityPhotoBox.self)
    }

    func acceptCityRules(version: Int) async throws {
        _ = try await postDetailed("api/seller/feed/rules/accept", body: ["version": version], as: EmptyData.self)
    }

    func cityFindSettings() async throws -> CityFindSettings {
        try await getDetailed("api/seller/city-find", as: CityFindSettings.self)
    }

    func saveCityFindSettings(allow: Bool, hours: Int) async throws -> CityFindSettings {
        try await putDetailed("api/seller/city-find",
                              body: ["allow_reserve": allow, "reserve_hours": hours],
                              as: CityFindSettings.self)
    }
}
