import Foundation

// Счётчик посещений (П-106). Право «Аналитика» — как у отчётов.
extension API {
    /// group: day|week|month; пусто — не передаём (сервер берёт day).
    func visits(period: String, group: String?) async throws -> VisReport {
        var q: [String: String] = ["period": period]
        if let g = group { q["group"] = g }
        return try await getDetailed("api/seller/visits", query: q, as: VisReport.self)
    }

    func productVisits(productId: Int, period: String) async throws -> VisReport {
        try await get("api/seller/products/\(productId)/visits", query: ["period": period], as: VisReport.self)
    }

    func visitsProducts(period: String, sort: String, dir: String, flag: String?, page: Int) async throws -> VisProductsPage {
        var q: [String: String] = ["period": period, "sort": sort, "dir": dir,
                                   "page": String(page), "per_page": "25"]
        if let f = flag { q["flag"] = f }
        return try await getDetailed("api/seller/visits/products", query: q, as: VisProductsPage.self)
    }

    /// Excel-выгрузка («Выгрузить в Excel») — те же параметры периода; файл во временную папку.
    func exportVisitsXlsx(period: String, group: String?) async throws -> URL {
        var q: [String: String] = ["period": period, "format": "xlsx"]
        if let g = group { q["group"] = g }
        return try await downloadFile("api/seller/visits/export", query: q, fallbackName: "visits.xlsx")
    }
}
