import SwiftUI
import Charts

// ============================================================================
//  «Посещения» (П-106) — счётчик посещений страницы заведения и товаров.
//   • GET /api/seller/visits?period=&group=       — все блоки отчёта
//   • GET /api/seller/visits/products?…           — таблица товаров (сортировка, флаги)
//   • GET /api/seller/visits/export?format=xlsx   — «Выгрузить в Excel»
//  Право — «Аналитика», как у отчётов. Старый сервер (404/405) — «Доступно после
//  обновления сайта». Тепловая карта — разреженная (дополняем 7×24 нулями).
// ============================================================================

// ── Подписи и форматирование ────────────────────────────────────────────────
enum VisFmt {
    static let unavailable = "Доступно после обновления сайта"

    static func num(_ n: Int?) -> String { "\(n ?? 0)" }

    /// 31.5 → «31,5», 87.0 → «87».
    static func dec(_ v: Double) -> String {
        guard v.isFinite, abs(v) < 1e12 else { return "—" }
        let r = (v * 10).rounded() / 10
        if r == r.rounded() { return "\(Int(r))" }
        return "\(r)".replacingOccurrences(of: ".", with: ",")
    }

    static func pct(_ v: Double?) -> String {
        guard let v = v else { return "—" }
        return dec(v) + " %"
    }

    /// «+12 %» / «−5,5 %» / «0 %»; nil — в прошлом периоде было 0, сравнивать не с чем.
    static func change(_ v: Double?) -> String? {
        guard let v = v, v.isFinite else { return nil }
        if v > 0 { return "+" + dec(v) + " %" }
        if v < 0 { return "−" + dec(-v) + " %" }
        return "0 %"
    }

    static func changeColor(_ v: Double?) -> Color {
        guard let v = v else { return Brand.muted }
        if v > 0 { return Brand.green }
        if v < 0 { return Brand.red }
        return Brand.muted
    }

    /// 42 → «42 с», 125 → «2 мин 5 с».
    static func duration(_ sec: Double?) -> String {
        guard let s = sec, s.isFinite, s >= 0, s < 1e7 else { return "—" }
        let t = Int(s.rounded())
        if t < 60 { return "\(t) с" }
        let m = t / 60
        let r = t % 60
        return r == 0 ? "\(m) мин" : "\(m) мин \(r) с"
    }

    static func platform(_ key: String?) -> String {
        switch key ?? "" {
        case "ios": return "iPhone"
        case "android": return "Android"
        case "web_mobile": return "Сайт с телефона"
        case "web_desktop": return "Сайт с компьютера"
        default: return key ?? "—"
        }
    }

    static func source(_ key: String?) -> String {
        switch key ?? "" {
        case "home": return "Главная"
        case "search": return "Поиск"
        case "menu": return "Меню"
        case "map": return "Карта"
        case "feed": return "Лента"
        case "push": return "Уведомление"
        case "link": return "Ссылка"
        case "promo": return "Акция"
        case "qr": return "QR-код"
        case "other": return "Другое"
        default: return key ?? "—"
        }
    }

    /// Неделя/месяц — для длинных периодов, чтобы график не рисовал сотни столбиков.
    static func group(for period: String) -> String? {
        switch period {
        case "quarter": return "week"
        case "year": return "month"
        default: return nil
        }
    }

    static func hourLabel(_ h: Int) -> String { h < 10 ? "0\(h)" : "\(h)" }

    static func fraction(_ value: Int?, of total: Int) -> CGFloat {
        guard total > 0 else { return 0 }
        let v = Swift.min(Swift.max(value ?? 0, 0), total)
        return CGFloat(v) / CGFloat(total)
    }
}

/// Полоска-доля.
struct VisBar: View {
    let fraction: CGFloat
    var color: Color = Brand.accent
    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Brand.chip)
                Capsule().fill(color).frame(width: geo.size.width * fraction)
            }
        }
        .frame(height: 6)
    }
}

/// Строка таблицы товаров (общая для /visits/products и запасного top_products).
struct VisRowItem: Identifiable {
    let id: Int
    let name: String
    let views: Int
    let uniques: Int
    let carts: Int
    let orders: Int
    let conversion: Double?
    let flags: [String]
    let searchHits: Int
}

// ── Модель экрана ───────────────────────────────────────────────────────────
@MainActor
final class VisitsViewModel: ObservableObject {
    @Published var data: VisReport?
    @Published var state: LoadState = .idle
    @Published var unavailable = false
    @Published var period = "30days" {
        didSet { if period != oldValue { periodChanged() } }
    }

    // Товары
    @Published var rows: [VisProductRow] = []
    @Published var flagCounts: VisFlagCounts?
    @Published var productsState: LoadState = .idle
    @Published var productsUnavailable = false
    @Published var sort = "views"
    @Published var dir = "desc"
    @Published var flag: String?
    @Published var page = 1
    @Published var pages = 1
    @Published var loadingMore = false

    // Excel
    @Published var exporting = false
    @Published var exportError: String?
    @Published var shareFile: ShareFile?

    private var loadGen = 0
    private var productsGen = 0
    private var loadedPeriod: String?

    private func periodChanged() {
        Task { await reloadAll() }
    }

    func reloadAll() async {
        await load()
        await loadProducts(reset: true)
    }

    func load() async {
        loadGen += 1
        let myGen = loadGen
        if data == nil { state = .loading }
        do {
            let fresh = try await API.shared.visits(period: period, group: VisFmt.group(for: period))
            guard myGen == loadGen else { return }
            data = fresh
            unavailable = false
            loadedPeriod = period
            state = .loaded
        } catch is CancellationError {
            if myGen == loadGen && state == .loading { state = .idle }
        } catch let e as APIDetailedError where e.status == 404 || e.status == 405 {
            guard myGen == loadGen else { return }
            data = nil
            unavailable = true
            state = .loaded
        } catch {
            guard myGen == loadGen else { return }
            if loadedPeriod != period { data = nil }
            state = .failed(error.localizedDescription)
        }
    }

    func loadProducts(reset: Bool) async {
        if reset {
            productsGen += 1
            page = 1
        } else {
            guard page < pages, !loadingMore else { return }
        }
        let myGen = productsGen
        let target = reset ? 1 : page + 1
        if reset {
            if rows.isEmpty { productsState = .loading }
        } else {
            loadingMore = true
        }
        defer { if !reset { loadingMore = false } }
        do {
            let res = try await API.shared.visitsProducts(period: period, sort: sort, dir: dir, flag: flag, page: target)
            guard myGen == productsGen else { return }
            let items = res.items ?? []
            if reset { rows = items } else { rows.append(contentsOf: items) }
            flagCounts = res.flagCounts ?? flagCounts
            page = target
            pages = Swift.max(res.pages ?? 1, 1)
            productsUnavailable = false
            productsState = .loaded
        } catch is CancellationError {
            if myGen == productsGen && productsState == .loading { productsState = .idle }
        } catch let e as APIDetailedError where e.status == 404 || e.status == 405 {
            guard myGen == productsGen else { return }
            rows = []
            productsUnavailable = true
            productsState = .loaded
        } catch {
            guard myGen == productsGen else { return }
            if reset { rows = [] }
            productsState = .failed(error.localizedDescription)
        }
    }

    func setSort(_ key: String) {
        if sort == key {
            dir = dir == "desc" ? "asc" : "desc"
        } else {
            sort = key
            dir = "desc"
        }
        Task { await loadProducts(reset: true) }
    }

    func setFlag(_ value: String?) {
        guard flag != value else { return }
        flag = value
        Task { await loadProducts(reset: true) }
    }

    func exportExcel() async {
        guard !exporting else { return }
        exporting = true
        exportError = nil
        defer { exporting = false }
        do {
            let url = try await API.shared.exportVisitsXlsx(period: period, group: VisFmt.group(for: period))
            shareFile = ShareFile(url: url)
        } catch is CancellationError {
        } catch {
            exportError = error.localizedDescription
        }
    }

    /// Строки для таблицы: с сервера (часть 2) или, если её нет, top_products основного отчёта.
    var tableItems: [VisRowItem] {
        if !productsUnavailable {
            return rows.map { r in
                VisRowItem(id: r.id, name: r.name ?? "Товар", views: r.views ?? 0, uniques: r.uniques ?? 0,
                           carts: r.carts ?? 0, orders: r.orders ?? 0, conversion: r.conversionPct,
                           flags: r.flags ?? [], searchHits: r.searchHits ?? 0)
            }
        }
        let top = data?.topProducts ?? []
        return top.map { r in
            VisRowItem(id: r.id, name: r.name ?? "Товар", views: r.views ?? 0, uniques: r.uniques ?? 0,
                       carts: r.carts ?? 0, orders: r.orders ?? 0, conversion: r.conversionPct,
                       flags: [], searchHits: 0)
        }
    }
}

// ── Экран ───────────────────────────────────────────────────────────────────
struct VisitsView: View {
    @StateObject private var vm = VisitsViewModel()

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                Picker("Период", selection: $vm.period) {
                    ForEach(AnalyticsViewModel.periods, id: \.0) { value, title in
                        Text(title).tag(value)
                    }
                }
                .pickerStyle(.segmented)

                if let d = vm.data {
                    Group {
                        periodNote(d)
                        pageCard(d)
                        seriesCard(d)
                        devicesCard(d)
                        sourcesCard(d)
                        whenCard(d)
                        visitorsCard(d)
                    }
                    Group {
                        engagementCard(d)
                        funnelCard(d)
                        queriesCard(d)
                        campaignsCard(d)
                    }
                    Group {
                        modelsCard(d)
                        productsCard()
                        exportCard
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .background(Brand.bg.ignoresSafeArea())
        .navigationTitle("Посещения")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await vm.reloadAll() }
        .listState(vm.state, isEmpty: vm.data == nil,
                   emptyIcon: "eye", emptyTitle: vm.unavailable ? VisFmt.unavailable : "Нет данных",
                   retry: { Task { await vm.reloadAll() } })
        .task { await vm.reloadAll() }
        .sheet(item: $vm.shareFile) { file in
            ShareSheet(items: [file.url])
        }
    }

    // ── Период ───────────────────────────────────────────────────────────────
    @ViewBuilder
    private func periodNote(_ d: VisReport) -> some View {
        if let p = d.period, let f = p.from, let t = p.to {
            Text("\(DayFill.shortLabel(f)) — \(DayFill.shortLabel(t))")
                .font(.footnote).foregroundColor(Brand.muted)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // ── Страница заведения ───────────────────────────────────────────────────
    private func pageCard(_ d: VisReport) -> some View {
        SectionCard(title: "Страница заведения") {
            HStack(alignment: .top, spacing: 12) {
                metric("Просмотры", d.totals?.views, change: d.compare?.viewsChangePct)
                metric("Уникальные посетители", d.totals?.uniques, change: d.compare?.uniquesChangePct)
            }
            Text("Изменение — к прошлому периоду такой же длины")
                .font(.caption2).foregroundColor(Brand.muted)
        }
    }

    private func metric(_ title: String, _ value: Int?, change: Double?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundColor(Brand.muted)
            Text(VisFmt.num(value)).font(.title2.weight(.bold)).foregroundColor(Brand.text)
            if let c = VisFmt.change(change) {
                Text(c).font(.caption.weight(.semibold)).foregroundColor(VisFmt.changeColor(change))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // ── График по дням ───────────────────────────────────────────────────────
    @ViewBuilder
    private func seriesCard(_ d: VisReport) -> some View {
        let points = d.series ?? []
        if !points.isEmpty {
            let axis = DayFill.axisKeys(points.compactMap { $0.date })
            SectionCard(title: "Просмотры по дням") {
                Chart(points) { p in
                    BarMark(x: .value("День", p.date ?? ""), y: .value("Просмотры", p.views ?? 0))
                        .foregroundStyle(Brand.accent.opacity(0.35))
                    LineMark(x: .value("День", p.date ?? ""), y: .value("Уникальные", p.uniques ?? 0))
                        .foregroundStyle(Brand.accent)
                }
                .chartXAxis { dayAxis(axis) }
                .frame(height: 160)
                HStack(spacing: 14) {
                    legend("Просмотры", Brand.accent.opacity(0.35))
                    legend("Уникальные", Brand.accent)
                }
            }
        }
    }

    private func dayAxis(_ keys: [String]) -> some AxisContent {
        AxisMarks(values: keys) { value in
            AxisGridLine()
            AxisValueLabel {
                if let k = value.as(String.self) {
                    Text(DayFill.shortLabel(k)).font(.caption2)
                }
            }
        }
    }

    private func legend(_ title: String, _ color: Color) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(title).font(.caption).foregroundColor(Brand.muted)
        }
    }

    // ── Устройства ───────────────────────────────────────────────────────────
    @ViewBuilder
    private func devicesCard(_ d: VisReport) -> some View {
        let rows = d.byPlatform ?? []
        if !rows.isEmpty {
            let total = rows.reduce(0) { $0 + ($1.views ?? 0) }
            SectionCard(title: "Устройства") {
                ForEach(rows) { r in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(VisFmt.platform(r.platform)).font(.subheadline).foregroundColor(Brand.text)
                            Spacer()
                            Text("\(VisFmt.num(r.views)) · уник. \(VisFmt.num(r.uniques))")
                                .font(.subheadline.weight(.semibold)).foregroundColor(Brand.text)
                        }
                        VisBar(fraction: VisFmt.fraction(r.views, of: total))
                    }
                    .padding(.vertical, 2)
                }
                Text("Один человек на двух платформах считается в каждой, поэтому сумма уникальных может быть больше общей")
                    .font(.caption2).foregroundColor(Brand.muted)
            }
        }
    }

    // ── Откуда приходят ──────────────────────────────────────────────────────
    @ViewBuilder
    private func sourcesCard(_ d: VisReport) -> some View {
        let rows = d.bySource ?? []
        if !rows.isEmpty {
            let total = rows.reduce(0) { $0 + ($1.views ?? 0) }
            SectionCard(title: "Откуда приходят") {
                ForEach(rows) { r in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(VisFmt.source(r.source)).font(.subheadline).foregroundColor(Brand.text)
                            Spacer()
                            Text(VisFmt.num(r.views)).font(.subheadline.weight(.semibold)).foregroundColor(Brand.text)
                        }
                        VisBar(fraction: VisFmt.fraction(r.views, of: total))
                    }
                    .padding(.vertical, 2)
                }
                if let n = d.rawDays {
                    Text("За последние \(n) дн.").font(.caption2).foregroundColor(Brand.muted)
                }
            }
        }
    }

    // ── Когда смотрят ────────────────────────────────────────────────────────
    private func whenCard(_ d: VisReport) -> some View {
        SectionCard(title: "Когда смотрят") {
            hoursChart(d)
            Text("День недели и час").font(.caption.weight(.semibold)).foregroundColor(Brand.muted)
            VisHeatmap(cells: d.heatmap ?? [])
            Text("Часы — по времени города заведения, за последние \(d.hourlyDays ?? 30) дн.")
                .font(.caption2).foregroundColor(Brand.muted)
        }
    }

    private static func hourMap(_ rows: [VisHourRow]) -> [Int: Int] {
        var out: [Int: Int] = [:]
        for r in rows {
            if let h = r.hour { out[h] = r.views ?? 0 }
        }
        return out
    }

    private func hoursChart(_ d: VisReport) -> some View {
        let byHour = Self.hourMap(d.byHour ?? [])
        let hours = Array(0..<24)
        return Chart(hours, id: \.self) { h in
            BarMark(x: .value("Час", VisFmt.hourLabel(h)), y: .value("Просмотры", byHour[h] ?? 0))
                .foregroundStyle(Brand.accent)
        }
        .chartXAxis {
            AxisMarks(values: ["00", "06", "12", "18", "23"])
        }
        .frame(height: 130)
    }

    // ── Посетители ───────────────────────────────────────────────────────────
    @ViewBuilder
    private func visitorsCard(_ d: VisReport) -> some View {
        if let v = d.visitors {
            SectionCard(title: "Посетители") {
                InfoRow(label: "Новые", value: VisFmt.num(v.new))
                InfoRow(label: "Вернувшиеся", value: VisFmt.num(v.returning))
                InfoRow(label: "Вошедшие в аккаунт", value: VisFmt.num(v.loggedIn))
                InfoRow(label: "Гости", value: VisFmt.num(v.guests))
                if let f = v.frequency {
                    Divider().overlay(Brand.border)
                    Text("Как часто заходят").font(.caption.weight(.semibold)).foregroundColor(Brand.muted)
                    InfoRow(label: "Один раз", value: VisFmt.num(f.once))
                    InfoRow(label: "2–3 раза", value: VisFmt.num(f.twoThree))
                    InfoRow(label: "4 раза и больше", value: VisFmt.num(f.fourPlus))
                }
            }
        }
    }

    // ── Вовлечённость ────────────────────────────────────────────────────────
    @ViewBuilder
    private func engagementCard(_ d: VisReport) -> some View {
        if let e = d.engagement {
            SectionCard(title: "Вовлечённость") {
                if (e.measured ?? 0) == 0 && e.avgSeconds == nil {
                    // Глубина считается по самим просмотрам, без замеров времени (сайт, П-106).
                    if let depth = e.depthAvg {
                        InfoRow(label: "Глубина (карточек за визит)", value: VisFmt.dec(depth))
                    }
                    Text("Время на странице и отказы появятся, когда накопятся замеры").font(.subheadline).foregroundColor(Brand.muted)
                } else {
                    InfoRow(label: "Среднее время на странице", value: VisFmt.duration(e.avgSeconds))
                    InfoRow(label: "Отказы (меньше 5 с)", value: VisFmt.pct(e.bouncePct))
                    InfoRow(label: "Глубина (карточек за визит)",
                            value: e.depthAvg.map { VisFmt.dec($0) } ?? "—")
                }
            }
        }
    }

    // ── Путь к покупке ───────────────────────────────────────────────────────
    @ViewBuilder
    private func funnelCard(_ d: VisReport) -> some View {
        if let f = d.funnel {
            let top = Swift.max(f.views ?? 0, 1)
            SectionCard(title: "Путь к покупке") {
                funnelStep("Просмотр", f.views, pct: nil, of: top, color: Brand.accent)
                funnelStep("В корзину", f.carts, pct: f.cartPct, of: top, color: Brand.amber)
                funnelStep("Оформление", f.checkouts, pct: f.checkoutPct, of: top, color: Brand.amber)
                funnelStep("Заказ", f.orders, pct: f.orderPct, of: top, color: Brand.green)
                Text("Процент — от предыдущего шага. Заказы — онлайн-заказы, оформленные через Yumurta")
                    .font(.caption2).foregroundColor(Brand.muted)
                platformFunnel(d)
            }
        }
    }

    private func funnelStep(_ title: String, _ value: Int?, pct: Double?, of top: Int, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(title).font(.caption).foregroundColor(Brand.muted)
                Spacer()
                Text(funnelValue(value, pct))
                    .font(.caption.weight(.bold)).foregroundColor(Brand.text)
            }
            VisBar(fraction: VisFmt.fraction(value, of: top), color: color)
        }
        .padding(.vertical, 2)
    }

    private func funnelValue(_ value: Int?, _ pct: Double?) -> String {
        if pct == nil { return VisFmt.num(value) }
        return "\(VisFmt.num(value)) · \(VisFmt.pct(pct))"
    }

    @ViewBuilder
    private func platformFunnel(_ d: VisReport) -> some View {
        let rows = d.funnelByPlatform ?? []
        if !rows.isEmpty {
            Divider().overlay(Brand.border)
            Text("По платформам: просмотры → корзина → оформление → заказ")
                .font(.caption.weight(.semibold)).foregroundColor(Brand.muted)
            ForEach(rows) { r in
                InfoRow(label: VisFmt.platform(r.platform), value: platformFunnelValue(r))
            }
        }
    }

    private func platformFunnelValue(_ r: VisFunnelPlatform) -> String {
        let checkouts = r.checkouts.map { "\($0)" } ?? "—"
        return "\(VisFmt.num(r.views)) → \(VisFmt.num(r.carts)) → \(checkouts) → \(VisFmt.num(r.orders))"
    }

    // ── Поисковые запросы ────────────────────────────────────────────────────
    @ViewBuilder
    private func queriesCard(_ d: VisReport) -> some View {
        let rows = d.topQueries ?? []
        if !rows.isEmpty {
            SectionCard(title: "Поисковые запросы") {
                ForEach(rows) { r in
                    InfoRow(label: r.query ?? "—", value: VisFmt.num(r.views))
                }
                Text("Запросы, с которых пришли на страницу (от 3 посетителей)")
                    .font(.caption2).foregroundColor(Brand.muted)
            }
        }
    }

    // ── Метки кампаний ───────────────────────────────────────────────────────
    @ViewBuilder
    private func campaignsCard(_ d: VisReport) -> some View {
        let rows = d.campaigns ?? []
        if !rows.isEmpty {
            SectionCard(title: "Метки кампаний") {
                ForEach(rows) { r in
                    InfoRow(label: r.campaign ?? "—", value: "\(VisFmt.num(r.views)) · уник. \(VisFmt.num(r.uniques))")
                }
            }
        }
    }

    // ── Модели телефонов ─────────────────────────────────────────────────────
    @ViewBuilder
    private func modelsCard(_ d: VisReport) -> some View {
        let models = d.devices?.models ?? []
        let apps = d.devices?.appVersions ?? []
        let systems = d.devices?.osVersions ?? []
        if !models.isEmpty || !apps.isEmpty || !systems.isEmpty {
            SectionCard(title: "Модели телефонов") {
                ForEach(models) { r in
                    InfoRow(label: r.model ?? "—", value: VisFmt.num(r.uniques))
                }
                if !models.isEmpty {
                    Text("Показаны модели, у которых не меньше 5 посетителей")
                        .font(.caption2).foregroundColor(Brand.muted)
                }
                if !apps.isEmpty {
                    Divider().overlay(Brand.border)
                    Text("Версии приложения").font(.caption.weight(.semibold)).foregroundColor(Brand.muted)
                    ForEach(Array(apps.enumerated()), id: \.offset) { _, r in
                        InfoRow(label: "\(VisFmt.platform(r.platform)) \(r.version ?? "—")", value: VisFmt.num(r.uniques))
                    }
                }
                if !systems.isEmpty {
                    Divider().overlay(Brand.border)
                    Text("Версии системы").font(.caption.weight(.semibold)).foregroundColor(Brand.muted)
                    ForEach(Array(systems.enumerated()), id: \.offset) { _, r in
                        InfoRow(label: "\(VisFmt.platform(r.platform)) \(r.osVersion ?? "—")", value: VisFmt.num(r.uniques))
                    }
                }
            }
        }
    }

    // ── Товары ───────────────────────────────────────────────────────────────
    private func productsCard() -> some View {
        SectionCard(title: "Товары") {
            if !vm.productsUnavailable {
                flagChips
                sortChips
            }
            productRows
            if vm.page < vm.pages && !vm.productsUnavailable {
                Button { Task { await vm.loadProducts(reset: false) } } label: {
                    Text(vm.loadingMore ? "Загрузка…" : "Показать ещё")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .disabled(vm.loadingMore)
            }
        }
    }

    private var flagChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip("Все", selected: vm.flag == nil) { vm.setFlag(nil) }
                chip(flagTitle("Смотрят, но не покупают", vm.flagCounts?.viewedNotBought),
                     selected: vm.flag == "viewed_not_bought") { vm.setFlag("viewed_not_bought") }
                chip(flagTitle("Закончился, а его ищут", vm.flagCounts?.outOfStockDemand),
                     selected: vm.flag == "out_of_stock_demand") { vm.setFlag("out_of_stock_demand") }
            }
        }
    }

    private func flagTitle(_ title: String, _ count: Int?) -> String {
        "\(title) · \(VisFmt.num(count))"
    }

    private var sortChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                sortChip("Просмотры", "views")
                sortChip("Уникальные", "uniques")
                sortChip("В корзину", "carts")
                sortChip("Заказы", "orders")
                sortChip("Конверсия", "conversion")
            }
        }
    }

    private func sortChip(_ title: String, _ key: String) -> some View {
        let active = vm.sort == key
        let arrow = vm.dir == "desc" ? " ↓" : " ↑"
        let label = active ? title + arrow : title
        return chip(label, selected: active) { vm.setSort(key) }
    }

    private func chip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundColor(selected ? Color.white : Brand.text)
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(selected ? Brand.accent : Brand.chip)
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var productRows: some View {
        let items = vm.tableItems
        if vm.productsState == .loading && items.isEmpty && !vm.productsUnavailable {
            ProgressView().frame(maxWidth: .infinity)
        } else if items.isEmpty, case .failed(let msg) = vm.productsState {
            Text(msg).font(.footnote).foregroundColor(Brand.red)
        } else if items.isEmpty {
            Text("Нет данных по товарам за период").font(.subheadline).foregroundColor(Brand.muted)
        } else {
            ForEach(items) { it in
                productRow(it)
                Divider().overlay(Brand.border)
            }
        }
    }

    private func productRow(_ it: VisRowItem) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(it.name).font(.subheadline.weight(.semibold)).foregroundColor(Brand.text).lineLimit(2)
            Text(productLine(it)).font(.caption).foregroundColor(Brand.muted)
            HStack(spacing: 6) {
                if it.flags.contains("viewed_not_bought") {
                    StatusBadge(text: "Смотрят, но не покупают", color: Brand.amber)
                }
                if it.flags.contains("out_of_stock_demand") {
                    StatusBadge(text: "Закончился, а его ищут", color: Brand.red)
                    if it.searchHits > 0 {
                        Text("ищут: \(it.searchHits)").font(.caption2).foregroundColor(Brand.muted)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func productLine(_ it: VisRowItem) -> String {
        let conv = VisFmt.pct(it.conversion)
        return "Просмотры \(it.views) · уник. \(it.uniques) · в корзину \(it.carts) · заказы \(it.orders) · конв. \(conv)"
    }

    // ── Excel ────────────────────────────────────────────────────────────────
    private var exportCard: some View {
        SectionCard {
            Button { Task { await vm.exportExcel() } } label: {
                HStack {
                    Label("Выгрузить в Excel", systemImage: "square.and.arrow.up")
                    Spacer()
                    if vm.exporting { ProgressView() }
                }
            }
            .disabled(vm.exporting)
            if let err = vm.exportError {
                Text(err).font(.footnote).foregroundColor(Brand.red)
            }
        }
    }
}

// ── Тепловая карта 7×24 (dow 1=Пн…7=Вс; разреженная — недостающее = 0) ──────
struct VisHeatmap: View {
    let cells: [VisHeatCell]

    private static let days = ["Пн", "Вт", "Ср", "Чт", "Пт", "Сб", "Вс"]

    private var matrix: [[Int]] {
        var m = Array(repeating: Array(repeating: 0, count: 24), count: 7)
        for c in cells {
            guard let dow = c.dow, let h = c.hour, dow >= 1, dow <= 7, h >= 0, h < 24 else { continue }
            m[dow - 1][h] += c.views ?? 0
        }
        return m
    }

    var body: some View {
        let m = matrix
        let top = Swift.max(m.flatMap { $0 }.max() ?? 1, 1)
        VStack(alignment: .leading, spacing: 3) {
            ForEach(0..<7, id: \.self) { day in
                HStack(spacing: 2) {
                    Text(Self.days[day])
                        .font(.system(size: 9))
                        .foregroundColor(Brand.muted)
                        .frame(width: 20, alignment: .leading)
                    ForEach(0..<24, id: \.self) { hour in
                        RoundedRectangle(cornerRadius: 2)
                            .fill(cellColor(m[day][hour], top: top))
                            .frame(maxWidth: .infinity)
                            .aspectRatio(1, contentMode: .fit)
                    }
                }
            }
            HStack(spacing: 2) {
                Spacer().frame(width: 20)
                ForEach(0..<24, id: \.self) { hour in
                    Text(hour % 6 == 0 ? "\(hour)" : "")
                        .font(.system(size: 7))
                        .foregroundColor(Brand.muted)
                        .frame(maxWidth: .infinity)
                }
            }
        }
    }

    private func cellColor(_ value: Int, top: Int) -> Color {
        guard value > 0 else { return Brand.chip }
        let intensity = 0.2 + 0.8 * Double(value) / Double(top)
        return Brand.accent.opacity(intensity)
    }
}

// ── «Просмотры за 30 дней» в карточке товара ─────────────────────────────────
@MainActor
final class ProductVisitsModel: ObservableObject {
    @Published var report: VisReport?
    private var loadedId: Int?

    /// Тихо: нет права, старый сервер или сбой — раздел просто не показываем.
    func load(productId: Int) async {
        guard loadedId != productId else { return }
        do {
            report = try await API.shared.productVisits(productId: productId, period: "30days")
            loadedId = productId
        } catch {
            report = nil
        }
    }
}

struct ProductVisitsSection: View {
    let report: VisReport?

    var body: some View {
        if let r = report {
            Section("Просмотры за 30 дней") {
                InfoRow(label: "Просмотры", value: VisFmt.num(r.totals?.views))
                InfoRow(label: "Уникальные посетители", value: VisFmt.num(r.totals?.uniques))
                InfoRow(label: "В корзину", value: VisFmt.num(r.funnel?.carts))
                InfoRow(label: "Заказы", value: VisFmt.num(r.funnel?.orders))
            }
        }
    }
}
