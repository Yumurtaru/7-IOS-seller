import Foundation

// ============================================================================
//  Счётчик посещений (П-106): GET /api/seller/visits, /api/seller/visits/products,
//  /api/seller/products/{id}/visits. Продавец декодирует БЕЗ convertFromSnakeCase —
//  у каждой модели явные CodingKeys со ВСЕМИ свойствами. Числа и проценты —
//  толерантно (87 / 31.5 / "31.5" / null); все поля optional: старый сервер не падает.
// ============================================================================

struct VisPeriod: Decodable {
    var from: String?
    var to: String?
    @LenientInt var days: Int?
    var group: String?
    enum CodingKeys: String, CodingKey { case from, to, days, group }
}

struct VisTotals: Decodable {
    @LenientInt var views: Int?
    @LenientInt var uniques: Int?
    enum CodingKeys: String, CodingKey { case views, uniques }
}

struct VisPlatformRow: Decodable, Identifiable {
    var platform: String?
    @LenientInt var views: Int?
    @LenientInt var uniques: Int?
    var id: String { platform ?? "" }
    enum CodingKeys: String, CodingKey { case platform, views, uniques }
}

struct VisSeriesPoint: Decodable, Identifiable {
    var date: String?
    @LenientInt var views: Int?
    @LenientInt var uniques: Int?
    var id: String { date ?? "" }
    enum CodingKeys: String, CodingKey { case date, views, uniques }
}

struct VisEngagement: Decodable {
    @LenientDouble var avgSeconds: Double?
    @LenientDouble var bouncePct: Double?
    @LenientInt var measured: Int?
    @LenientDouble var depthAvg: Double?
    enum CodingKeys: String, CodingKey {
        case measured
        case avgSeconds = "avg_seconds"
        case bouncePct = "bounce_pct"
        case depthAvg = "depth_avg"
    }
}

struct VisFunnel: Decodable {
    @LenientInt var views: Int?
    @LenientInt var carts: Int?
    @LenientInt var checkouts: Int?
    @LenientInt var orders: Int?
    @LenientDouble var cartPct: Double?
    @LenientDouble var checkoutPct: Double?
    @LenientDouble var orderPct: Double?
    enum CodingKeys: String, CodingKey {
        case views, carts, checkouts, orders
        case cartPct = "cart_pct"
        case checkoutPct = "checkout_pct"
        case orderPct = "order_pct"
    }
}

struct VisFunnelPlatform: Decodable, Identifiable {
    var platform: String?
    @LenientInt var views: Int?
    @LenientInt var carts: Int?
    @LenientInt var checkouts: Int?
    @LenientInt var orders: Int?
    var id: String { platform ?? "" }
    enum CodingKeys: String, CodingKey { case platform, views, carts, checkouts, orders }
}

struct VisCompare: Decodable {
    var prevFrom: String?
    var prevTo: String?
    @LenientInt var views: Int?
    @LenientInt var uniques: Int?
    @LenientDouble var viewsChangePct: Double?
    @LenientDouble var uniquesChangePct: Double?
    enum CodingKeys: String, CodingKey {
        case views, uniques
        case prevFrom = "prev_from"
        case prevTo = "prev_to"
        case viewsChangePct = "views_change_pct"
        case uniquesChangePct = "uniques_change_pct"
    }
}

struct VisFrequency: Decodable {
    @LenientInt var once: Int?
    @LenientInt var twoThree: Int?
    @LenientInt var fourPlus: Int?
    enum CodingKeys: String, CodingKey {
        case once
        case twoThree = "two_three"
        case fourPlus = "four_plus"
    }
}

struct VisVisitors: Decodable {
    @LenientInt var new: Int?
    @LenientInt var returning: Int?
    @LenientInt var loggedIn: Int?
    @LenientInt var guests: Int?
    var frequency: VisFrequency?
    enum CodingKeys: String, CodingKey {
        case new, returning, guests, frequency
        case loggedIn = "logged_in"
    }
}

struct VisHourRow: Decodable, Identifiable {
    @LenientInt var hour: Int?
    @LenientInt var views: Int?
    var id: Int { hour ?? -1 }
    enum CodingKeys: String, CodingKey { case hour, views }
}

struct VisHeatCell: Decodable {
    @LenientInt var dow: Int?
    @LenientInt var hour: Int?
    @LenientInt var views: Int?
    enum CodingKeys: String, CodingKey { case dow, hour, views }
}

struct VisSourceRow: Decodable, Identifiable {
    var source: String?
    @LenientInt var views: Int?
    var id: String { source ?? "" }
    enum CodingKeys: String, CodingKey { case source, views }
}

struct VisQueryRow: Decodable, Identifiable {
    var query: String?
    @LenientInt var views: Int?
    var id: String { query ?? "" }
    enum CodingKeys: String, CodingKey { case query, views }
}

struct VisCampaignRow: Decodable, Identifiable {
    var campaign: String?
    @LenientInt var views: Int?
    @LenientInt var uniques: Int?
    var id: String { campaign ?? "" }
    enum CodingKeys: String, CodingKey { case campaign, views, uniques }
}

struct VisVersionRow: Decodable {
    var platform: String?
    var version: String?
    var osVersion: String?
    @LenientInt var uniques: Int?
    enum CodingKeys: String, CodingKey {
        case platform, version, uniques
        case osVersion = "os_version"
    }
}

struct VisModelRow: Decodable, Identifiable {
    var model: String?
    @LenientInt var uniques: Int?
    var id: String { model ?? "" }
    enum CodingKeys: String, CodingKey { case model, uniques }
}

struct VisDevices: Decodable {
    var appVersions: [VisVersionRow]?
    var osVersions: [VisVersionRow]?
    var models: [VisModelRow]?
    enum CodingKeys: String, CodingKey {
        case models
        case appVersions = "app_versions"
        case osVersions = "os_versions"
    }
}

struct VisTopProduct: Decodable, Identifiable {
    @LenientInt var productId: Int?
    var name: String?
    @LenientInt var views: Int?
    @LenientInt var uniques: Int?
    @LenientInt var carts: Int?
    @LenientInt var orders: Int?
    @LenientDouble var conversionPct: Double?
    var id: Int { productId ?? -1 }
    enum CodingKeys: String, CodingKey {
        case name, views, uniques, carts, orders
        case productId = "product_id"
        case conversionPct = "conversion_pct"
    }
}

struct VisProductsTotal: Decodable {
    @LenientInt var views: Int?
    enum CodingKeys: String, CodingKey { case views }
}

struct VisProductRef: Decodable {
    @LenientInt var id: Int?
    var name: String?
    enum CodingKeys: String, CodingKey { case id, name }
}

/// GET /api/seller/visits и /api/seller/products/{id}/visits (у товара — product, без top_products).
struct VisReport: Decodable {
    var period: VisPeriod?
    var totals: VisTotals?
    var byPlatform: [VisPlatformRow]?
    var series: [VisSeriesPoint]?
    var engagement: VisEngagement?
    var funnel: VisFunnel?
    var funnelByPlatform: [VisFunnelPlatform]?
    var compare: VisCompare?
    var visitors: VisVisitors?
    var byHour: [VisHourRow]?
    var heatmap: [VisHeatCell]?
    @LenientInt var hourlyDays: Int?
    var bySource: [VisSourceRow]?
    var topQueries: [VisQueryRow]?
    var campaigns: [VisCampaignRow]?
    var devices: VisDevices?
    @LenientInt var rawDays: Int?
    var topProducts: [VisTopProduct]?
    var productsTotal: VisProductsTotal?
    var product: VisProductRef?
    enum CodingKeys: String, CodingKey {
        case period, totals, series, engagement, funnel, compare, visitors, heatmap
        case campaigns, devices, product
        case byPlatform = "by_platform"
        case funnelByPlatform = "funnel_by_platform"
        case byHour = "by_hour"
        case hourlyDays = "hourly_days"
        case bySource = "by_source"
        case topQueries = "top_queries"
        case rawDays = "raw_days"
        case topProducts = "top_products"
        case productsTotal = "products_total"
    }
}

struct VisThresholds: Decodable {
    @LenientInt var viewedNotBoughtMinUniques: Int?
    @LenientDouble var viewedNotBoughtMaxConversionPct: Double?
    @LenientInt var outOfStockMinDemand: Int?
    enum CodingKeys: String, CodingKey {
        case viewedNotBoughtMinUniques = "viewed_not_bought_min_uniques"
        case viewedNotBoughtMaxConversionPct = "viewed_not_bought_max_conversion_pct"
        case outOfStockMinDemand = "out_of_stock_min_demand"
    }
}

struct VisFlagCounts: Decodable {
    @LenientInt var viewedNotBought: Int?
    @LenientInt var outOfStockDemand: Int?
    @LenientInt var outOfStock: Int?
    enum CodingKeys: String, CodingKey {
        case viewedNotBought = "viewed_not_bought"
        case outOfStockDemand = "out_of_stock_demand"
        case outOfStock = "out_of_stock"
    }
}

struct VisProductRow: Decodable, Identifiable {
    @LenientInt var productId: Int?
    var name: String?
    @LenientInt var views: Int?
    @LenientInt var uniques: Int?
    @LenientInt var carts: Int?
    @LenientInt var orders: Int?
    @LenientDouble var conversionPct: Double?
    @LenientDecimal var stockQty: Decimal?
    @LenientBool var outOfStock: Bool?
    var flags: [String]?
    @LenientInt var searchHits: Int?
    var id: Int { productId ?? -1 }
    enum CodingKeys: String, CodingKey {
        case name, views, uniques, carts, orders, flags
        case productId = "product_id"
        case conversionPct = "conversion_pct"
        case stockQty = "stock_qty"
        case outOfStock = "out_of_stock"
        case searchHits = "search_hits"
    }
}

/// GET /api/seller/visits/products.
struct VisProductsPage: Decodable {
    var period: VisPeriod?
    var sort: String?
    var dir: String?
    var flag: String?
    var thresholds: VisThresholds?
    var flagCounts: VisFlagCounts?
    var items: [VisProductRow]?
    @LenientInt var total: Int?
    @LenientInt var page: Int?
    @LenientInt var pages: Int?
    enum CodingKeys: String, CodingKey {
        case period, sort, dir, flag, thresholds, items, total, page, pages
        case flagCounts = "flag_counts"
    }
}
