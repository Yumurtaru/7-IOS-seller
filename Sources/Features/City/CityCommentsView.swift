import SwiftUI

// ============================================================================
//  Комментарии к своему посту: список, ответ от имени заведения, удаление.
//  GET/POST /api/seller/feed/posts/{id}/comments, DELETE .../feed/comments/{id}.
//  Ответ — один уровень вложенности (parent_id = верхний комментарий).
// ============================================================================

@MainActor
final class CityCommentsModel: ObservableObject {
    let post: CityPost
    @Published var comments: [CityComment] = []
    @Published var replies: [Int: [CityComment]] = [:]
    @Published var state: LoadState = .idle
    @Published var error: String?
    @Published var busy = false
    @Published var hasMore = false
    private var cursor: String?
    private var loadingMore = false
    /// Круг Б: client_id комментария — тот же при повторе того же текста (сервер не задвоит).
    private var attempt = CityAttemptId()

    init(post: CityPost) { self.post = post }

    func load() async {
        if comments.isEmpty { state = .loading }
        do {
            let page = try await API.shared.cityComments(postId: post.id, cursor: nil)
            comments = page.items ?? []
            cursor = page.nextCursor
            hasMore = !(page.nextCursor ?? "").isEmpty
            state = .loaded
        } catch is CancellationError {
            if state == .loading { state = .idle }
        } catch {
            state = .failed(CityErr.text(error))
        }
    }

    func loadMore() async {
        guard hasMore, !loadingMore, let c = cursor else { return }
        loadingMore = true
        defer { loadingMore = false }
        do {
            let page = try await API.shared.cityComments(postId: post.id, cursor: c)
            let known = Set(comments.map { $0.id })
            comments.append(contentsOf: (page.items ?? []).filter { !known.contains($0.id) })
            cursor = page.nextCursor
            hasMore = !(page.nextCursor ?? "").isEmpty
        } catch {
            hasMore = false
        }
    }

    func loadReplies(of parent: CityComment) async {
        do {
            let page = try await API.shared.cityComments(postId: post.id, cursor: nil, parentId: parent.id)
            replies[parent.id] = page.items ?? []
        } catch {
            self.error = CityErr.text(error)
        }
    }

    /// parent — верхний комментарий, которому отвечаем (nil — новый комментарий от заведения).
    func send(text: String, parent: CityComment?) async -> Bool {
        guard !busy else { return false }
        busy = true
        defer { busy = false }
        error = nil
        do {
            let cid = attempt.id(for: "\(post.id)|\(parent?.id ?? 0)|\(text)")
            _ = try await API.shared.replyCityComment(postId: post.id, text: text, parentId: parent?.id, clientId: cid)
            attempt.reset()
            await load()
            if let p = parent { await loadReplies(of: p) }
            return true
        } catch {
            self.error = CityErr.text(error)
            return false
        }
    }

    func remove(_ c: CityComment) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        error = nil
        do {
            try await API.shared.deleteCityComment(id: c.id)
        } catch {
            self.error = CityErr.text(error)
        }
        await load()
        if let pid = c.parentId, pid > 0, let parent = comments.first(where: { $0.id == pid }) {
            await loadReplies(of: parent)
        }
    }
}

struct CityCommentsView: View {
    let post: CityPost
    @StateObject private var model: CityCommentsModel
    @State private var draft = ""
    @State private var replyTo: CityComment?
    @State private var deleteTarget: CityComment?
    @State private var showDeleteDialog = false

    init(post: CityPost) {
        self.post = post
        _model = StateObject(wrappedValue: CityCommentsModel(post: post))
    }

    var body: some View {
        VStack(spacing: 0) {
            List {
                Section {
                    CityPostRow(post: post)
                        .listRowBackground(Brand.card)
                }
                if let err = model.error {
                    Text(err).font(.footnote).foregroundColor(Brand.red)
                        .listRowBackground(Brand.card)
                }
                Section("Комментарии") {
                    ForEach(model.comments) { c in
                        commentBlock(c)
                            .listRowBackground(Brand.card)
                            .onAppear { loadMoreIfLast(c) }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .refreshable { await model.load() }
            .listState(model.state, isEmpty: false, emptyIcon: "bubble.left", emptyTitle: "Комментариев пока нет",
                       retry: { Task { await model.load() } })
            composer
        }
        .background(Brand.bg.ignoresSafeArea())
        .navigationTitle("Комментарии")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Удалить комментарий?", isPresented: $showDeleteDialog, titleVisibility: .visible) {
            Button("Удалить", role: .destructive) { confirmDelete() }
            Button("Отмена", role: .cancel) { deleteTarget = nil }
        }
        .task { await model.load() }
    }

    // ── Комментарий с ответами ──────────────────────────────────────────────
    private func commentBlock(_ c: CityComment) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            commentRow(c, canReply: true)
            let list = model.replies[c.id] ?? []
            ForEach(list) { r in
                commentRow(r, canReply: false)
                    .padding(.leading, 18)
            }
            if (c.repliesCount ?? 0) > list.count {
                Button("Показать ответы (\(c.repliesCount ?? 0))") {
                    Task { await model.loadReplies(of: c) }
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.plain)
                .foregroundColor(Brand.accent)
                .padding(.leading, 18)
            }
        }
    }

    private func commentRow(_ c: CityComment, canReply: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(authorName(c)).font(.caption.weight(.bold)).foregroundColor(Brand.text)
                Spacer()
                Text(DateFmt.short(c.createdAt)).font(.caption2).foregroundColor(Brand.muted)
            }
            Text(c.text ?? "").font(.subheadline).foregroundColor(Brand.text)
            HStack(spacing: 16) {
                if canReply {
                    Button("Ответить") { replyTo = c }
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.plain)
                        .foregroundColor(Brand.accent)
                }
                if c.canDelete ?? false {
                    Button("Удалить") { askDelete(c) }
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.plain)
                        .foregroundColor(Brand.red)
                }
            }
        }
    }

    private func authorName(_ c: CityComment) -> String {
        let name = c.author?.name ?? ""
        if name.isEmpty { return "Житель" }
        return (c.author?.isMe ?? false) ? "\(name) (вы)" : name
    }

    // ── Поле ответа ─────────────────────────────────────────────────────────
    private var composer: some View {
        VStack(spacing: 6) {
            if let target = replyTo {
                HStack {
                    Text("Ответ для: \(authorName(target))")
                        .font(.caption).foregroundColor(Brand.muted)
                    Spacer()
                    Button { replyTo = nil } label: { Image(systemName: "xmark.circle") }
                        .buttonStyle(.plain).foregroundColor(Brand.muted)
                }
            }
            HStack(spacing: 8) {
                TextField("Ответ от имени заведения", text: $draft)
                    .textFieldStyle(.roundedBorder)
                Button { send() } label: {
                    Image(systemName: "paperplane.fill").font(.title3)
                }
                .tint(Brand.accent)
                .disabled(!canSend)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Brand.card)
    }

    private var canSend: Bool {
        let t = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        return !t.isEmpty && t.count <= 1000 && !model.busy
    }

    // ── Действия ────────────────────────────────────────────────────────────
    private func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let parent = replyTo
        Task { @MainActor in
            let ok = await model.send(text: text, parent: parent)
            if ok {
                draft = ""
                replyTo = nil
            }
        }
    }

    private func askDelete(_ c: CityComment) {
        deleteTarget = c
        showDeleteDialog = true
    }

    private func confirmDelete() {
        guard let c = deleteTarget else { return }
        deleteTarget = nil
        Task { await model.remove(c) }
    }

    private func loadMoreIfLast(_ c: CityComment) {
        guard let last = model.comments.last, last.id == c.id else { return }
        Task { await model.loadMore() }
    }
}
