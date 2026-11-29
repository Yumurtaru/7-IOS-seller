import Foundation

// ============================================================================
//  Волна 29: локальный поиск по списку. Регистр, «ё» = «е», пробелы по краям
//  и двойные не мешают; пустой запрос = весь список.
// ============================================================================
enum SearchText {
    /// Нижний регистр, «ё» → «е», пробелы по краям убраны, внутри схлопнуты в один.
    static func normalize(_ s: String?) -> String {
        guard let s else { return "" }
        let lowered = s.lowercased().replacingOccurrences(of: "ё", with: "е")
        return lowered.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    /// Совпадает ли хотя бы одно из полей с запросом (по части слова). Пустой запрос — совпадает всё.
    static func matches(_ query: String, in fields: [String?]) -> Bool {
        let q = normalize(query)
        if q.isEmpty { return true }
        return fields.contains { normalize($0).contains(q) }
    }

    /// Запрос для сервера: пробелы по краям убраны, пустой — nil (параметр не отправляем).
    static func serverQuery(_ s: String) -> String? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }
}
