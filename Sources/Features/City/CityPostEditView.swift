import SwiftUI
import PhotosUI
import UIKit
import CoreLocation

// ============================================================================
//  Создание и правка поста заведения (POST/PUT /api/seller/feed/posts).
//  Текст 1…2000, тема из stats.topics, до 5 фото (HEIC → JPEG, сторона ≤ 2048,
//  качество 0.85), опрос (2…6 вариантов по ≤100 знаков, срок 1…30 дней) —
//  только при создании. Правка — только пока can_edit, пост уходит на проверку.
// ============================================================================

enum CityPhotoPrep {
    static let maxSide: CGFloat = 2048
    static let quality: CGFloat = 0.85
    static let maxPhotos = 5

    /// Любое изображение (в т.ч. HEIC, уже раскодированное в UIImage) → JPEG для загрузки.
    static func jpeg(_ image: UIImage) -> Data? {
        ImageCompressor.jpegForUpload(image, maxSide: maxSide, quality: quality)
    }
}

/// Фото в черновике: уже загруженное (photoId) или выбранное и ещё не отправленное (image).
struct CityDraftPhoto: Identifiable {
    let id = UUID()
    var photoId: Int?
    var url: URL?
    var image: UIImage?
}

/// Мультивыбор фото из галереи.
struct CityPhotosPicker: UIViewControllerRepresentable {
    let limit: Int
    let onPick: ([UIImage]) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var cfg = PHPickerConfiguration()
        cfg.filter = .images
        cfg.selectionLimit = max(1, limit)
        let picker = PHPickerViewController(configuration: cfg)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ vc: PHPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class ImageBox {
        var items: [UIImage?] = []
    }

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let parent: CityPhotosPicker
        init(_ parent: CityPhotosPicker) { self.parent = parent }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            let providers = results.map { $0.itemProvider }.filter { $0.canLoadObject(ofClass: UIImage.self) }
            let done = parent.onPick
            parent.dismiss()
            if providers.isEmpty { return }
            let box = ImageBox()
            box.items = Array(repeating: nil, count: providers.count)
            let group = DispatchGroup()
            for (index, provider) in providers.enumerated() {
                group.enter()
                provider.loadObject(ofClass: UIImage.self) { object, _ in
                    let image = object as? UIImage
                    DispatchQueue.main.async {
                        box.items[index] = image
                        group.leave()
                    }
                }
            }
            group.notify(queue: .main) {
                done(box.items.compactMap { $0 })
            }
        }
    }
}

/// Разовая геолокация «Где я сейчас» (А5457) — только по нажатию. Делегат обязан иметь didFailWithError.
final class CityLocator: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var pending: ((CLLocationCoordinate2D?) -> Void)?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
    }

    /// Точнее обычного (точка заведения на карте). Пост ленты — прежние 100 м.
    convenience init(accuracy: CLLocationAccuracy) {
        self.init()
        manager.desiredAccuracy = accuracy
    }

    /// done вызывается один раз на главном потоке: координата или nil (нет доступа/не определилось).
    /// Точность последнего определения, м (для выбора точки заведения). nil — не определено.
    private(set) var lastAccuracy: Double?

    func request(done: @escaping (CLLocationCoordinate2D?) -> Void) {
        lastAccuracy = nil
        pending = done
        handle(manager.authorizationStatus)
    }

    private func handle(_ status: CLAuthorizationStatus) {
        guard pending != nil else { return }
        switch status {
        case .notDetermined:
            manager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse, .authorizedAlways:
            manager.requestLocation()
        default:
            finish(nil)
        }
    }

    private func finish(_ c: CLLocationCoordinate2D?) {
        let cb = pending
        pending = nil
        cb?(c)
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        if manager.authorizationStatus != .notDetermined { handle(manager.authorizationStatus) }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        if let l = locations.last, l.horizontalAccuracy >= 0 { lastAccuracy = l.horizontalAccuracy }
        finish(locations.last?.coordinate)
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        finish(nil)
    }
}

@MainActor
final class CityPostEditModel: ObservableObject {
    @Published var topic: String = "news"
    @Published var text: String = ""
    @Published var photos: [CityDraftPhoto] = []
    @Published var withPoll = false
    @Published var options: [String] = ["", ""]
    @Published var days = 3
    @Published var busy = false
    @Published var error: String?
    // А5457: место поста. placeTouched == false при правке — ключ place в PUT не уходит.
    @Published var placeLat: Double?
    @Published var placeLng: Double?
    @Published var placeLabel: String = ""
    @Published var placeTouched = false
    @Published var shopLat: Double?
    @Published var shopLng: Double?
    @Published var locating = false
    private let locator = CityLocator()
    let placeLabelLimit = 80

    let editing: CityPost?
    let textLimit = 2000
    /// Круг Б: client_id новой записи — тот же при повторе без правок (сервер не задвоит пост).
    private var attempt = CityAttemptId()

    init(post: CityPost?) {
        editing = post
        if let p = post {
            topic = p.topic ?? "news"
            text = p.text ?? ""
            photos = (p.photos ?? []).map {
                CityDraftPhoto(photoId: $0.photoId, url: API.imageURL($0.thumb ?? $0.card), image: nil)
            }
            if let pl = p.place, let la = pl.lat, let ln = pl.lng {
                placeLat = la
                placeLng = ln
                placeLabel = pl.label ?? ""
            }
        }
    }

    var hasPlace: Bool { placeLat != nil && placeLng != nil }

    /// Координаты заведения из настроек — для кнопки «У заведения». Нет — кнопка скрыта.
    func loadShopCoords() async {
        guard let s = try? await API.shared.settings(), let shop = s.shop else { return }
        guard let la = shop.lat, let ln = shop.lng else { return }
        let d1 = NSDecimalNumber(decimal: la).doubleValue
        let d2 = NSDecimalNumber(decimal: ln).doubleValue
        if Self.coordOk(d1, d2) {
            shopLat = d1
            shopLng = d2
        }
    }

    static func coordOk(_ lat: Double, _ lng: Double) -> Bool {
        if lat < -90 || lat > 90 || lng < -180 || lng > 180 { return false }
        return !(abs(lat) < 1e-9 && abs(lng) < 1e-9)
    }

    func useShopPlace() {
        guard let la = shopLat, let ln = shopLng else { return }
        placeLat = la
        placeLng = ln
        placeTouched = true
    }

    func clearPlace() {
        placeLat = nil
        placeLng = nil
        placeLabel = ""
        placeTouched = true
    }

    func locateMe() {
        if locating { return }
        locating = true
        error = nil
        locator.request { [weak self] coord in
            Task { @MainActor in
                guard let self = self else { return }
                self.locating = false
                if let c = coord, Self.coordOk(c.latitude, c.longitude) {
                    self.placeLat = c.latitude
                    self.placeLng = c.longitude
                    self.placeTouched = true
                } else {
                    self.error = "Не удалось определить местоположение. Проверьте доступ к геолокации в настройках."
                }
            }
        }
    }

    /// Тело place: nil — ключ не слать; NSNull — «убрать»; словарь — задать.
    private func placeBodyValue() -> Any? {
        var obj: [String: Any]?
        if let la = placeLat, let ln = placeLng, Self.coordOk(la, ln) {
            var d: [String: Any] = ["lat": la, "lng": ln]
            let l = placeLabel.trimmingCharacters(in: .whitespacesAndNewlines)
            if !l.isEmpty { d["label"] = String(l.prefix(placeLabelLimit)) }
            obj = d
        }
        if editing != nil {
            if !placeTouched { return nil }
            if let o = obj { return o }
            return NSNull()
        }
        return obj
    }

    var isPollPost: Bool { editing?.poll != nil }

    var trimmedOptions: [String] {
        options.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    var canSave: Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty || t.count > textLimit { return false }
        if editing == nil && withPoll && trimmedOptions.count < 2 { return false }
        return !busy
    }

    func addImages(_ images: [UIImage]) {
        let room = CityPhotoPrep.maxPhotos - photos.count
        for img in images.prefix(max(0, room)) {
            photos.append(CityDraftPhoto(photoId: nil, url: nil, image: img))
        }
    }

    /// nil — сохранено; иначе текст ошибки. rulesNeeded — сервер просит принять правила.
    func save() async -> (saved: Bool, rulesNeeded: Bool) {
        guard canSave else { return (false, false) }
        busy = true
        error = nil
        defer { busy = false }
        do {
            var ids: [Int] = []
            for i in photos.indices {
                if let pid = photos[i].photoId { ids.append(pid); continue }
                guard let img = photos[i].image, let data = CityPhotoPrep.jpeg(img) else {
                    error = "Не удалось подготовить фото. Уберите его и выберите другое."
                    return (false, false)
                }
                let box = try await API.shared.uploadCityPhoto(jpeg: data)
                guard let pid = box.photo?.photoId else {
                    error = "Сервер не принял фото — попробуйте ещё раз"
                    return (false, false)
                }
                photos[i].photoId = pid   // повтор «Сохранить» не грузит это фото второй раз
                ids.append(pid)
            }
            let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if let post = editing {
                var body: [String: Any?] = ["text": clean, "topic": isPollPost ? "poll" : topic, "photo_ids": ids]
                if !isPollPost, let pv = placeBodyValue() { body["place"] = pv }
                _ = try await API.shared.updateCityPost(id: post.id, body: body)
            } else {
                var body: [String: Any?] = ["text": clean, "topic": withPoll ? "poll" : topic, "photo_ids": ids]
                if withPoll {
                    let poll: [String: Any] = ["options": trimmedOptions, "closes_in_days": days]
                    body["poll"] = poll
                } else if let pv = placeBodyValue() {
                    body["place"] = pv
                }
                body["client_id"] = attempt.id(for: CityAttemptId.fingerprint(body))
                _ = try await API.shared.createCityPost(body: body)
                attempt.reset()
            }
            return (true, false)
        } catch {
            if CityErr.needsRules(error) { return (false, true) }
            self.error = CityErr.text(error)
            return (false, false)
        }
    }
}

struct CityPostEditView: View {
    let topics: [CityTopic]
    let onSaved: () -> Void
    let onRulesNeeded: () -> Void

    @StateObject private var model: CityPostEditModel
    @Environment(\.dismiss) private var dismiss
    @State private var showPicker = false

    init(post: CityPost?, topics: [CityTopic], onSaved: @escaping () -> Void, onRulesNeeded: @escaping () -> Void) {
        self.topics = topics
        self.onSaved = onSaved
        self.onRulesNeeded = onRulesNeeded
        _model = StateObject(wrappedValue: CityPostEditModel(post: post))
    }

    private var topicChoices: [CityTopic] {
        topics.filter { $0.code != "poll" && ($0.code ?? "").isEmpty == false }
    }

    var body: some View {
        NavigationView {
            Form {
                if model.editing == nil || !model.isPollPost {
                    topicSection
                }
                textSection
                photosSection
                if !model.withPoll && !model.isPollPost {
                    placeSection
                }
                if model.editing == nil {
                    pollSection
                }
                if let err = model.error {
                    Section { Text(err).font(.footnote).foregroundColor(Brand.red) }
                        .listRowBackground(Brand.card)
                }
                if model.editing != nil {
                    Section {
                        Text("После правки пост снова уйдёт на проверку.")
                            .font(.footnote).foregroundColor(Brand.muted)
                    }
                    .listRowBackground(Brand.card)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Brand.bg.ignoresSafeArea())
            .onAppear { pickFirstTopicIfNeeded() }
            .task { await model.loadShopCoords() }
            .navigationTitle(model.editing == nil ? "Новый пост" : "Правка поста")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Отмена") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(model.busy ? "Отправка…" : "Опубликовать") { save() }
                        .disabled(!model.canSave)
                }
            }
            .sheet(isPresented: $showPicker) {
                CityPhotosPicker(limit: CityPhotoPrep.maxPhotos - model.photos.count) { images in
                    model.addImages(images)
                }
            }
        }
    }

    // ── Секции ──────────────────────────────────────────────────────────────
    private var topicSection: some View {
        Section("Тема") {
            if model.withPoll {
                Text("Голос города").foregroundColor(Brand.muted)
            } else if topicChoices.isEmpty {
                Text("Темы загрузятся вместе с экраном ленты").font(.footnote).foregroundColor(Brand.muted)
            } else {
                Picker("Тема", selection: $model.topic) {
                    ForEach(topicChoices) { t in
                        Text(t.label ?? t.code ?? "").tag(t.code ?? "")
                    }
                }
            }
        }
        .listRowBackground(Brand.card)
    }

    private var textSection: some View {
        Section {
            TextEditor(text: $model.text)
                .frame(minHeight: 140)
            HStack {
                Spacer()
                Text("\(model.text.count) / \(model.textLimit)")
                    .font(.caption)
                    .foregroundColor(model.text.count > model.textLimit ? Brand.red : Brand.muted)
            }
        } header: {
            Text((model.withPoll || model.isPollPost) ? "Вопрос" : "Текст")
        } footer: {
            Text("Ссылки, адреса сайтов и ники в тексте запрещены.")
        }
        .listRowBackground(Brand.card)
    }

    private var photosSection: some View {
        Section {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(model.photos) { ph in
                        photoCell(ph)
                    }
                    if model.photos.count < CityPhotoPrep.maxPhotos {
                        Button { showPicker = true } label: {
                            Image(systemName: "plus")
                                .font(.title2)
                                .frame(width: 72, height: 72)
                                .background(Brand.chip)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        } header: {
            Text("Фото (до 5)")
        }
        .listRowBackground(Brand.card)
    }

    private func photoCell(_ ph: CityDraftPhoto) -> some View {
        ZStack(alignment: .topTrailing) {
            if let img = ph.image {
                Image(uiImage: img)
                    .resizable().scaledToFill()
                    .frame(width: 72, height: 72)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            } else {
                CityThumb(url: ph.url, side: 72)
            }
            Button { removePhoto(ph) } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundColor(.white)
                    .background(Circle().fill(Color.black.opacity(0.5)))
            }
            .buttonStyle(.plain)
            .padding(3)
        }
    }

    private var placeHint: String {
        let t = model.topic
        if t == "lost" || t == "found" || t == "event" { return "Укажите место — так быстрее найдут" }
        return "Место необязательно. Его увидят в ленте под текстом поста."
    }

    private var placeSection: some View {
        Section {
            if model.hasPlace {
                Text("\u{1F4CD} Место выбрано").font(.subheadline).foregroundColor(Brand.text)
            }
            if model.shopLat != nil && model.shopLng != nil {
                Button("У заведения") { model.useShopPlace() }
            }
            Button(model.locating ? "Определяем…" : "Где я сейчас") { model.locateMe() }
                .disabled(model.locating)
            if model.hasPlace {
                TextField("Подпись места", text: placeLabelBinding)
                Button("Убрать место", role: .destructive) { model.clearPlace() }
            }
        } header: {
            Text("Место")
        } footer: {
            Text(placeHint)
        }
        .listRowBackground(Brand.card)
    }

    private var placeLabelBinding: Binding<String> {
        Binding<String>(
            get: { model.placeLabel },
            set: { newValue in
                model.placeLabel = String(newValue.prefix(model.placeLabelLimit))
                model.placeTouched = true
            }
        )
    }

    @ViewBuilder
    private var pollSection: some View {
        Section {
            Toggle("Добавить опрос («Голос города»)", isOn: $model.withPoll)
            if model.withPoll {
                ForEach(model.options.indices, id: \.self) { i in
                    TextField("Вариант \(i + 1)", text: optionBinding(i))
                }
                if model.options.count < 6 {
                    Button("Добавить вариант") { model.options.append("") }
                }
                if model.options.count > 2 {
                    Button("Убрать последний вариант", role: .destructive) { model.options.removeLast() }
                }
                Stepper("Опрос идёт дней: \(model.days)", value: $model.days, in: 1...30)
            }
        } header: {
            Text("Опрос")
        } footer: {
            if model.withPoll {
                Text("От 2 до 6 вариантов, до 100 знаков каждый. Текст выше — вопрос.")
            }
        }
        .listRowBackground(Brand.card)
    }

    // ── Помощники ───────────────────────────────────────────────────────────
    private func optionBinding(_ i: Int) -> Binding<String> {
        Binding<String>(
            get: { i < model.options.count ? model.options[i] : "" },
            set: { newValue in
                if i < model.options.count { model.options[i] = String(newValue.prefix(100)) }
            }
        )
    }

    /// Тема по умолчанию — первая из присланных сервером (коды не зашиты).
    private func pickFirstTopicIfNeeded() {
        let known = topicChoices.contains { $0.code == model.topic }
        if !known, let first = topicChoices.first?.code { model.topic = first }
    }

    private func removePhoto(_ ph: CityDraftPhoto) {
        model.photos.removeAll { $0.id == ph.id }
    }

    private func save() {
        Task { @MainActor in
            let res = await model.save()
            if res.saved {
                onSaved()
                dismiss()
            } else if res.rulesNeeded {
                onRulesNeeded()
            }
        }
    }
}
