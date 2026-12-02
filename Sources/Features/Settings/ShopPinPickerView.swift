import SwiftUI
import MapKit
import CoreLocation

// ============================================================================
//  «Точка на карте» заведения: карта на весь экран, перекрестие по центру,
//  точка = центр карты. Сохранение — POST /api/seller/settings/main (только lat/lng
//  или clear:["coords"]). deploymentTarget 16 — поэтому MKMapView, а не SwiftUI Map.
// ============================================================================

enum ShopPin {
    static func isValid(_ lat: Double, _ lng: Double) -> Bool {
        guard lat.isFinite, lng.isFinite else { return false }
        if abs(lat) > 90 || abs(lng) > 180 { return false }
        return !(lat == 0 && lng == 0)   // 0/0 сервер считает «не указано»
    }

    /// Адресная строка из геокода: «улица, дом, город»; нет данных — nil (тогда показываем координаты).
    static func addressLine(_ p: CLPlacemark?) -> String? {
        guard let p = p else { return nil }
        var street = [p.thoroughfare, p.subThoroughfare].compactMap { $0 }.joined(separator: " ")
        if street.isEmpty { street = p.name ?? "" }
        let parts = [street, p.locality ?? ""].filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    static func format(_ lat: Double, _ lng: Double) -> String {
        String(format: "%.5f, %.5f", lat, lng)
    }

    /// Источник точки в подписи блока (только если известен из ответа POST).
    static func sourceSuffix(_ source: String?) -> String {
        switch source {
        case "geocoder": return " (поставлена по адресу)"
        case "manual": return " (поставлена вручную)"
        default: return ""
        }
    }
}

/// Итог серверного поиска «Найти по адресу» (А5458): чистая логика выбора сообщения.
enum ShopGeoLookup: Sendable {
    case found(lat: Double, lng: Double, note: String)
    case message(String)   // показать и остановиться (не найден, нет адреса, 429/422)
    case fallback          // запасной геокодер телефона (unavailable, 404, сеть, разбор)

    static let notFoundText = "Адрес не найден — передвиньте карту или нажмите «Я сейчас в заведении»"

    /// Серверный поиск (один запрос, без повторов) и выбор исхода.
    /// nil — адрес пустой или поиск отменён (экран закрыли): ничего не показывать.
    static func lookup(_ address: String) async -> ShopGeoLookup? {
        let q = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return nil }
        do {
            let r = try await API.shared.geocodeShop(address: q)
            return from(r)
        } catch is CancellationError {
            return nil
        } catch {
            if Task.isCancelled { return nil }
            return from(error: error)
        }
    }

    static func from(_ r: ShopGeocodeResult) -> ShopGeoLookup {
        if r.found == true, let la = r.lat, let ln = r.lng, ShopPin.isValid(la, ln) {
            let label = (r.label ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if r.precision == "street" {
                return .found(lat: la, lng: ln,
                              note: label.isEmpty ? "Найдена только улица — передвиньте точку на вход"
                                                  : "Найдена только улица: \(label) — передвиньте точку на вход")
            }
            return .found(lat: la, lng: ln, note: label.isEmpty ? "Найдено по адресу" : "Найдено: \(label)")
        }
        switch r.reason {
        case "not_found": return .message(notFoundText)
        case "no_address": return .message("Сначала укажите адрес заведения и сохраните его")
        default: return .fallback
        }
    }

    static func from(error: Error) -> ShopGeoLookup {
        if let e = error as? APIDetailedError, e.status == 429 || e.status == 422 {
            return .message(e.message)
        }
        return .fallback   // 404 (старый сервер), сеть, разбор
    }
}

/// Город магазина для старта карты: центр (GET /api/v1/city-map) и название (GET /api/v1/cities).
/// Обе ручки — гость, конверт v1 {success, data, error}. Любая ошибка (сеть, 404 feature_disabled,
/// 422 city_required) — nil: карта стартует как раньше.
enum ShopPinCity {
    /// Запасной центр сервера (core/CityMap.php): у города нет координат — отдаётся Москва.
    private static let serverFallback = CLLocationCoordinate2D(latitude: 55.7558, longitude: 37.6173)

    private struct Center: Decodable {
        @LenientDouble var lat: Double?
        @LenientDouble var lng: Double?
    }
    private struct MapData: Decodable { let center: Center? }
    private struct MapEnv: Decodable { let success: Bool?; let data: MapData? }

    static func center(cityId: Int) async -> CLLocationCoordinate2D? {
        guard cityId > 0, var comps = URLComponents(string: API.base + "/api/v1/city-map") else { return nil }
        comps.queryItems = [URLQueryItem(name: "city_id", value: String(cityId)),
                            URLQueryItem(name: "layers", value: "outages")]
        guard let url = comps.url else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 10
        req.cachePolicy = .reloadIgnoringLocalCacheData
        ClientHeaders.apply(&req)
        guard let res = try? await URLSession.shared.data(for: req),
              (res.1 as? HTTPURLResponse)?.statusCode == 200,
              let env = try? JSONDecoder().decode(MapEnv.self, from: res.0), env.success != false,
              let la = env.data?.center?.lat, let ln = env.data?.center?.lng,
              ShopPin.isValid(la, ln) else { return nil }
        return CLLocationCoordinate2D(latitude: la, longitude: ln)
    }

    /// listed == false — список не получен (неизвестно); name == nil при listed — города нет среди активных.
    static func name(cityId: Int) async -> (listed: Bool, name: String?) {
        guard cityId > 0, let cities = try? await API.shared.poolCities(), !cities.isEmpty else { return (false, nil) }
        let n = cities.first { $0.id == cityId }?.name?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (true, (n?.isEmpty ?? true) ? nil : n)
    }

    /// Центр, которому можно верить: запасная Москва сервера — только для самой Москвы;
    /// город не в списке активных — сервер подставил бы другой город.
    static func trusted(_ c: CLLocationCoordinate2D?, listed: Bool, name: String?) -> CLLocationCoordinate2D? {
        guard let c = c else { return nil }
        if listed && name == nil { return nil }
        let isFallback = abs(c.latitude - serverFallback.latitude) < 1e-4 && abs(c.longitude - serverFallback.longitude) < 1e-4
        if isFallback && !(name ?? "").lowercased().contains("москв") { return nil }
        return c
    }

    /// «<город>, <адрес>», если город в адресе ещё не назван.
    static func query(address: String, city: String?) -> String {
        let a = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let city = city, !a.isEmpty, !a.lowercased().contains(city.lowercased()) else { return a }
        return city + ", " + a
    }
}

/// Команда «показать это место»: новый id — новое перемещение карты.
struct PinMapTarget {
    let id = UUID()
    let coordinate: CLLocationCoordinate2D
    let meters: Double
}

struct PinMapView: UIViewRepresentable {
    let target: PinMapTarget?
    var mapType: MKMapType = .standard
    let onCenter: (CLLocationCoordinate2D) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onCenter: onCenter) }

    // Coordinator без явного @MainActor: делегат MapKit и так вызывается на главном потоке,
    // а явная изоляция при неизолированном требовании протокола — ошибка в Swift 6.

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView()
        map.delegate = context.coordinator
        map.showsCompass = true
        map.isRotateEnabled = false
        map.showsUserLocation = true   // синяя точка «я»; разрешение не запрашивает
        map.mapType = mapType
        apply(target, to: map, coordinator: context.coordinator)
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        context.coordinator.onCenter = onCenter
        if map.mapType != mapType { map.mapType = mapType }
        apply(target, to: map, coordinator: context.coordinator)
    }

    private func apply(_ t: PinMapTarget?, to map: MKMapView, coordinator: Coordinator) {
        guard let t = t, t.id != coordinator.lastTarget else { return }
        coordinator.lastTarget = t.id
        let region = MKCoordinateRegion(center: t.coordinate, latitudinalMeters: t.meters, longitudinalMeters: t.meters)
        // setRegion может сразу вызвать regionDidChange — внутри обновления SwiftUI публиковать
        // нельзя; центр модель уже знает (show), этот вызов пропускаем.
        coordinator.applying = true
        map.setRegion(region, animated: false)
        coordinator.applying = false
    }

    final class Coordinator: NSObject, MKMapViewDelegate {
        var onCenter: (CLLocationCoordinate2D) -> Void
        var lastTarget: UUID?
        var applying = false

        init(onCenter: @escaping (CLLocationCoordinate2D) -> Void) {
            self.onCenter = onCenter
        }

        func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
            guard !applying else { return }
            onCenter(mapView.centerCoordinate)
        }
    }
}

@MainActor
final class ShopPinPickerModel: ObservableObject {
    @Published var target: PinMapTarget?
    @Published var center: CLLocationCoordinate2D?
    @Published var note: String?        // подсказка / предупреждение (оранжевая)
    @Published var error: String?       // отказ сервера
    @Published var busy = false
    @Published var locating = false
    @Published var geocoding = false
    @Published var done = false
    @Published var address: String?          // адрес под перекрестием (reverse-геокод)
    @Published var reducedAccuracy = false   // «Приблизительно»: нужна точная геопозиция

    private let locator = CityLocator(accuracy: kCLLocationAccuracyNearestTenMeters)
    private let geocoder = CLGeocoder()
    private let reverseGeocoder = CLGeocoder()   // отдельный: CLGeocoder — один запрос за раз
    private var addrTask: Task<Void, Never>?
    private var started = false
    /// Город магазина: центр (подсказка геокодеру и старт карты) и название (в строку запроса).
    private var cityCenter: CLLocationCoordinate2D?
    private var cityName: String?

    /// Старт: точка магазина → иначе серверный поиск адреса (А5458, один раз за открытие) →
    /// при его недоступности геокод телефона «<город>, <адрес>» рядом с центром города →
    /// иначе центр города → иначе общий план (геолокация — только по кнопке).
    func start(pin: (Double, Double)?, address: String, cityId: Int?) async {
        guard !started else { return }
        started = true
        refreshAccuracy()
        if let p = pin {
            show(CLLocationCoordinate2D(latitude: p.0, longitude: p.1), meters: 300)
            return
        }
        let q = address.trimmingCharacters(in: .whitespacesAndNewlines)
        geocoding = true
        // Сервер ищет параллельно с городом: город нужен и запасному геокодеру, и для старта карты.
        async let server = ShopGeoLookup.lookup(q)
        if let cid = cityId, cid > 0 {
            async let center = ShopPinCity.center(cityId: cid)
            async let named = ShopPinCity.name(cityId: cid)
            let (c, n) = await (center, named)
            cityName = n.name
            cityCenter = ShopPinCity.trusted(c, listed: n.listed, name: n.name)
        }
        let outcome = await server
        geocoding = false
        var message: String?
        switch outcome {
        case .found(let la, let ln, let text)?:
            show(CLLocationCoordinate2D(latitude: la, longitude: ln), meters: 300)
            note = text
            return
        case .message(let text)?:
            message = text
        case .fallback?:
            if await geocode(q) { return }
        case nil:
            break
        }
        if let c = cityCenter {
            // Центр города — двигать карту к заведению.
            show(c, meters: 12_000)
            fallbackCenter = c   // пока карту не сдвинули — сохранять нечего
        } else {
            // Общий план (Москва) — как раньше.
            let general = CLLocationCoordinate2D(latitude: 55.75, longitude: 37.62)
            show(general, meters: 1_500_000)
            fallbackCenter = general
        }
        if let m = message { note = m } else if !q.isEmpty { note = ShopGeoLookup.notFoundText }
    }

    /// Общий план без точки: пока центр не сдвинули, «Сохранить» выключена.
    private var fallbackCenter: CLLocationCoordinate2D?

    var canSave: Bool {
        guard let c = center, ShopPin.isValid(c.latitude, c.longitude) else { return false }
        return fallbackCenter == nil
    }

    /// Приблизительная геопозиция (iOS 14+): разрешение есть, но «Точное местоположение» выключено.
    func refreshAccuracy() {
        let m = CLLocationManager()
        let s = m.authorizationStatus
        let granted = (s == .authorizedWhenInUse || s == .authorizedAlways)
        reducedAccuracy = granted && m.accuracyAuthorization == .reducedAccuracy
    }

    /// Адрес под перекрестием: через ~0,4 с после остановки карты, предыдущий запрос отменяется.
    private func scheduleAddress(_ c: CLLocationCoordinate2D) {
        addrTask?.cancel()
        guard ShopPin.isValid(c.latitude, c.longitude) else { address = nil; return }
        let t: Task<Void, Never> = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            if Task.isCancelled { return }
            guard let self = self else { return }
            await self.reverse(c)
        }
        addrTask = t
    }

    private func reverse(_ c: CLLocationCoordinate2D) async {
        let g = reverseGeocoder
        g.cancelGeocode()
        let loc = CLLocation(latitude: c.latitude, longitude: c.longitude)
        let line: String? = await withCheckedContinuation { cont in
            g.reverseGeocodeLocation(loc, preferredLocale: Locale(identifier: "ru_RU")) { marks, _ in
                cont.resume(returning: ShopPin.addressLine(marks?.first))
            }
        }
        if Task.isCancelled { return }
        address = line   // нет сети/не нашли — nil: покажем координаты
    }

    func centerChanged(_ c: CLLocationCoordinate2D) {
        center = c
        address = nil
        scheduleAddress(c)
        if let f = fallbackCenter,
           CLLocation(latitude: f.latitude, longitude: f.longitude)
            .distance(from: CLLocation(latitude: c.latitude, longitude: c.longitude)) > 50 {
            fallbackCenter = nil
        }
    }

    private func show(_ c: CLLocationCoordinate2D, meters: Double) {
        fallbackCenter = nil
        target = PinMapTarget(coordinate: c, meters: meters)
        center = c
        address = nil
        scheduleAddress(c)
    }

    /// true — нашли и карта переехала. Запрос «<город>, <адрес>», подсказка — круг 30 км
    /// вокруг центра города (без центра — без подсказки).
    @discardableResult
    private func geocode(_ address: String) async -> Bool {
        geocoding = true
        defer { geocoding = false }
        let query = ShopPinCity.query(address: address, city: cityName)
        let region = cityCenter.map { CLCircularRegion(center: $0, radius: 30_000, identifier: "shop-city") }
        let g = geocoder
        g.cancelGeocode()   // один запрос за раз (требование CLGeocoder)
        // Колбэк — на главном потоке; наружу выходит только координата (Sendable).
        let found: CLLocationCoordinate2D? = await withCheckedContinuation { cont in
            g.geocodeAddressString(query, in: region, preferredLocale: Locale(identifier: "ru_RU")) { marks, _ in
                cont.resume(returning: marks?.first?.location?.coordinate)
            }
        }
        if let c = found, ShopPin.isValid(c.latitude, c.longitude) {
            show(c, meters: 300)
            return true
        }
        return false   // не нашли / нет сети — у вызывающего одна и та же подсказка
    }

    func findByAddress(_ address: String) {
        guard !geocoding else { return }
        let q = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else {
            note = "Адрес не указан — введите его в «Основных» или передвиньте карту"
            return
        }
        note = nil
        error = nil
        Task { @MainActor in
            await self.findServerFirst(q)
        }
    }

    /// Сначала серверный поиск; при unavailable/404/сбое — геокодер телефона.
    private func findServerFirst(_ q: String) async {
        geocoding = true
        let outcome = await ShopGeoLookup.lookup(q)
        geocoding = false
        switch outcome {
        case .found(let la, let ln, let text)?:
            show(CLLocationCoordinate2D(latitude: la, longitude: ln), meters: 300)
            note = text
        case .message(let text)?:
            note = text
        case .fallback?:
            let ok = await geocode(q)
            note = ok ? nil : ShopGeoLookup.notFoundText
        case nil:
            break
        }
    }

    func locateMe() {
        guard !locating else { return }
        locating = true
        note = nil
        error = nil
        locator.request { [weak self] coord in
            Task { @MainActor in
                guard let self = self else { return }
                self.locating = false
                self.refreshAccuracy()
                if let c = coord, ShopPin.isValid(c.latitude, c.longitude) {
                    self.show(c, meters: 200)
                    if let acc = self.locator.lastAccuracy, acc > 100 {
                        self.note = "Точность определения низкая (около \(Int(acc)) м). Проверьте, что маркер стоит на входе, и при необходимости передвиньте карту."
                    }
                } else {
                    self.note = "Не удалось определить местоположение. Проверьте доступ к геолокации в настройках или передвиньте карту."
                }
            }
        }
    }
}

struct ShopPinPickerView: View {
    @ObservedObject var vm: ShopSettingsViewModel
    @StateObject private var model = ShopPinPickerModel()
    @Environment(\.dismiss) private var dismiss
    @State private var hybrid = false
    @State private var confirmRemove = false

    var body: some View {
        // Карта БЕЗ ignoresSafeArea снизу: панель (safeAreaInset) сужает карту, и перекрестие,
        // стоящее оверлеем по центру карты, = centerCoordinate, который мы сохраняем.
        PinMapView(target: model.target, mapType: hybrid ? .hybrid : .standard) { c in
            model.centerChanged(c)
        }
        .overlay(crosshair)
        .overlay(alignment: .topTrailing) { typeSwitch }
        .safeAreaInset(edge: .bottom, spacing: 0) { controls }
        .navigationTitle("Точка на карте")
        .navigationBarTitleDisplayMode(.inline)
        .task { await model.start(pin: startPin, address: vm.address, cityId: vm.cityId) }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
            model.refreshAccuracy()   // вернулись из Настроек — переспросить точность
        }
        .confirmationDialog("Убрать точку заведения с карты?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Убрать точку", role: .destructive) { startRemove() }
            Button("Отмена", role: .cancel) { }
        }
    }

    /// Стандарт / гибрид (спутник).
    private var typeSwitch: some View {
        Picker("Вид карты", selection: $hybrid) {
            Text("Схема").tag(false)
            Text("Спутник").tag(true)
        }
        .pickerStyle(.segmented)
        .frame(width: 170)
        .padding(8)
    }

    private func startRemove() {
        Task { await removePoint() }
    }

    private func openAppSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url, options: [:], completionHandler: nil)
    }

    private var startPin: (Double, Double)? {
        if let la = vm.pinLat, let ln = vm.pinLng { return (la, ln) }
        return nil
    }

    /// Перекрестие: центр карты = точка заведения.
    private var crosshair: some View {
        ZStack {
            Circle().stroke(Brand.accent, lineWidth: 2).frame(width: 28, height: 28)
            Rectangle().fill(Brand.accent).frame(width: 2, height: 44)
            Rectangle().fill(Brand.accent).frame(width: 44, height: 2)
        }
        .shadow(color: Color.white.opacity(0.9), radius: 2)
        .allowsHitTesting(false)
    }

    private var busyNow: Bool { model.busy || vm.saving }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Передвиньте карту, чтобы маркер стоял на входе в заведение")
                .font(.footnote).foregroundColor(Brand.muted)
            if let a = model.address {
                Text(a).font(.footnote.weight(.semibold)).foregroundColor(Brand.text)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let c = model.center {
                Text(ShopPin.format(c.latitude, c.longitude))
                    .font(.footnote.weight(.semibold)).foregroundColor(Brand.text)
            }
            if model.reducedAccuracy {
                Text("Разрешите точное местоположение")
                    .font(.footnote).foregroundColor(Color.orange)
                Button { openAppSettings() } label: {
                    Text("Открыть настройки").font(.footnote.weight(.semibold))
                }
            }
            if let n = model.note {
                Text(n).font(.footnote).foregroundColor(Color.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let e = model.error {
                Text(e).font(.footnote).foregroundColor(Brand.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Button { model.locateMe() } label: {
                    HStack(spacing: 6) {
                        if model.locating { ProgressView().controlSize(.small) }
                        Text("Я сейчас в заведении").lineLimit(1).minimumScaleFactor(0.8)
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered).tint(Brand.accent)
                .disabled(model.locating || model.geocoding || busyNow)   // одно перемещение карты за раз
                Button { model.findByAddress(vm.address) } label: {
                    HStack(spacing: 6) {
                        if model.geocoding { ProgressView().controlSize(.small) }
                        Text("Найти по адресу").lineLimit(1).minimumScaleFactor(0.8)
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered).tint(Brand.accent)
                .disabled(model.geocoding || model.locating || busyNow)
            }
            Button { Task { await savePoint() } } label: {
                HStack(spacing: 6) {
                    if busyNow { ProgressView().controlSize(.small) }
                    Text("Сохранить точку").frame(maxWidth: .infinity)
                }
            }
            .buttonStyle(.borderedProminent).tint(Brand.accent)
            .disabled(busyNow || !canSave)
            if vm.pinLat != nil {
                Button(role: .destructive) { confirmRemove = true } label: {
                    Text("Убрать точку").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(busyNow)
            }
        }
        .padding(12)
        .background(Brand.card.ignoresSafeArea(edges: .bottom))
    }

    private var canSave: Bool { model.canSave }

    private func savePoint() async {
        guard let c = model.center else { return }
        model.busy = true
        model.error = nil
        let err = await vm.savePin(lat: c.latitude, lng: c.longitude)
        model.busy = false
        if let err = err { model.error = err } else { dismiss() }
    }

    private func removePoint() async {
        model.busy = true
        model.error = nil
        let err = await vm.clearPin()
        model.busy = false
        if let err = err { model.error = err } else { dismiss() }
    }
}
