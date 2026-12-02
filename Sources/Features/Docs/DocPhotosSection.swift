import SwiftUI

// ============================================================================
//  Круг Б (К-71): «Фото накладной» в карточке складского документа.
//  POST /stock-documents/{id}/photos (multipart, поле photo; не больше 20),
//  DELETE /stock-documents/{id}/photos/{ph}: у черновика — кто открыл документ,
//  у проведённого (доказательство) — только владелец (сервер 403 с текстом).
// ============================================================================

struct DocPhotosSection: View {
    let docId: Int
    let isDraft: Bool
    let isCancelled: Bool
    @State private var photos: [StockDocPhoto]
    @State private var busy = false
    @State private var error: String?
    @State private var showLibrary = false
    @State private var showCamera = false
    @State private var confirmDelete: StockDocPhoto?
    @State private var opened: PayLink?

    static let limit = 20

    init(docId: Int, photos: [StockDocPhoto], isDraft: Bool, isCancelled: Bool) {
        self.docId = docId
        self.isDraft = isDraft
        self.isCancelled = isCancelled
        _photos = State(initialValue: photos)
    }

    /// Удалять: у черновика — все, у проведённого — только владелец (как сервер).
    private var canDelete: Bool { isDraft || Session.shared.isOwner }

    var body: some View {
        Section {
            // Одна строка-контейнер: модификаторы листа на Section List раздал бы каждой строке.
            VStack(alignment: .leading, spacing: 10) {
                if !photos.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            ForEach(photos) { ph in
                                VStack(spacing: 4) {
                                    thumb(ph)
                                    // Как на Android: под превью — «Удалить» (у проведённого — только владельцу).
                                    if canDelete {
                                        Button("Удалить") { confirmDelete = ph }
                                            .font(.caption)
                                            .buttonStyle(.borderless)
                                            .foregroundColor(Brand.red)
                                            .disabled(busy)
                                    }
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
                if !isCancelled && photos.count < Self.limit {
                    Menu {
                        Button { showCamera = true } label: { Label("Камера", systemImage: "camera") }
                        Button { showLibrary = true } label: { Label("Галерея", systemImage: "photo.on.rectangle") }
                    } label: {
                        HStack {
                            Label("Добавить фото", systemImage: "camera.badge.ellipsis")
                            Spacer()
                            if busy { ProgressView() }
                        }
                    }
                    .disabled(busy)
                } else if photos.isEmpty {
                    Text("Фото нет").font(.footnote).foregroundColor(Brand.muted)
                }
            }
            .sheet(isPresented: $showLibrary) {
                PhotoLibraryPicker(onPick: { img in upload(img) }, onFail: { msg in error = msg })
            }
            .fullScreenCover(isPresented: $showCamera) {
                CameraPicker { img in upload(img) }
                    .ignoresSafeArea()
            }
            .sheet(item: $opened) { link in
                SafariView(url: link.url).ignoresSafeArea()
            }
            .confirmationDialog("Удалить фото?", isPresented: Binding(
                get: { confirmDelete != nil },
                set: { if !$0 { confirmDelete = nil } }
            ), titleVisibility: .visible, presenting: confirmDelete) { ph in
                Button("Удалить", role: .destructive) { remove(ph) }
                Button("Отмена", role: .cancel) { confirmDelete = nil }
            }
        } header: {
            Text("Фото накладной")
        } footer: {
            if let e = error {
                Text(e).foregroundColor(Brand.red)
            } else if photos.count >= Self.limit {
                Text("Не больше 20 фото")
            }
        }
        .listRowBackground(Brand.card)
    }

    private func thumb(_ ph: StockDocPhoto) -> some View {
        CachedAsyncImage(url: Self.url(ph.url), maxPixel: 256) { phase in
            if let img = phase.image {
                img.resizable().scaledToFill()
            } else {
                Color.gray.opacity(0.2)
            }
        }
        .frame(width: 84, height: 84)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
        .onTapGesture {
            if let u = Self.url(ph.fullUrl ?? ph.url) { opened = PayLink(url: u) }
        }
        .contextMenu {
            if canDelete {
                Button(role: .destructive) { confirmDelete = ph } label: { Label("Удалить фото", systemImage: "trash") }
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Фото накладной")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: "Открыть") {
            if let u = Self.url(ph.fullUrl ?? ph.url) { opened = PayLink(url: u) }
        }
        .accessibilityAction(named: "Удалить фото") {
            if canDelete { confirmDelete = ph }
        }
    }

    /// url сервера — путь от корня сайта («/assets/uploads/…»).
    static func url(_ path: String?) -> URL? {
        guard let p = path, !p.isEmpty else { return nil }
        if p.hasPrefix("http") { return URL(string: p) }
        return URL(string: API.base + (p.hasPrefix("/") ? p : "/" + p))
    }

    private func upload(_ img: UIImage) {
        guard !busy else { return }
        guard let data = ImageCompressor.jpegForUpload(img) else {
            error = "Не удалось подготовить фото — выберите другое"
            return
        }
        busy = true
        error = nil
        Task { @MainActor in
            defer { busy = false }
            do {
                let ph = try await API.shared.uploadDocumentPhoto(docId: docId, jpeg: data)
                photos.append(ph)
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func remove(_ ph: StockDocPhoto) {
        confirmDelete = nil
        guard !busy else { return }
        busy = true
        error = nil
        Task { @MainActor in
            defer { busy = false }
            do {
                try await API.shared.deleteDocumentPhoto(docId: docId, photoId: ph.id)
                photos.removeAll { $0.id == ph.id }
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
