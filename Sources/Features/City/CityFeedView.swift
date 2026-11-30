import SwiftUI

// ============================================================================
//  Лента города — посты от имени заведения (волна А5453).
//  GET /api/seller/feed/stats + /posts (свои посты со статусами), создание и
//  правка — CityPostEditView, комментарии — CityCommentsView.
//  Право сотрудника — «Акции» (promotions). Раздел выключен в админке —
//  404 feature_disabled: «Лента города выключена администратором».
// ============================================================================

enum CityFeedSheet: Identifiable {
    case rules
    case create
    case edit(CityPost)

    var id: String {
        switch self {
        case .rules: return "rules"
        case .create: return "create"
        case .edit(let p): return "edit\(p.id)"
        }
    }
}

@MainActor
final class CityFeedViewModel: ObservableObject {
    @Published var stats: CityStats?
    @Published var posts: [CityPost] = []
    @Published var state: LoadState = .idle
    @Published var disabled = false
    @Published var error: String?
    @Published var busy = false
    private var cursor: String?
    @Published var hasMore = false
    private var loadingMore = false

    func load() async {
        if posts.isEmpty { state = .loading }
        do {
            stats = try await API.shared.cityStats()
            let page = try await API.shared.cityPosts(cursor: nil)
            posts = page.items ?? []
            cursor = page.nextCursor
            hasMore = !(page.nextCursor ?? "").isEmpty
            disabled = false
            state = .loaded
        } catch is CancellationError {
            if state == .loading { state = .idle }
        } catch {
            if CityErr.isDisabled(error, any404: true) {
                disabled = true
                state = .loaded
            } else {
                state = .failed(error.localizedDescription)
            }
        }
    }

    func loadMore() async {
        guard hasMore, !loadingMore, let c = cursor else { return }
        loadingMore = true
        defer { loadingMore = false }
        do {
            let page = try await API.shared.cityPosts(cursor: c)
            let known = Set(posts.map { $0.id })
            posts.append(contentsOf: (page.items ?? []).filter { !known.contains($0.id) })
            cursor = page.nextCursor
            hasMore = !(page.nextCursor ?? "").isEmpty
        } catch {
            hasMore = false
        }
    }

    func delete(_ post: CityPost) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        error = nil
        do {
            try await API.shared.deleteCityPost(id: post.id)
        } catch {
            self.error = CityErr.text(error)
        }
        await load()   // и после ошибки — показать настоящее состояние
    }

    /// Правила приняты: версия — из stats.
    func acceptRules() async -> String? {
        let v = stats?.rules?.version ?? stats?.rulesVersion ?? 0
        do {
            try await API.shared.acceptCityRules(version: v)
            stats = try await API.shared.cityStats()
            return nil
        } catch {
            return CityErr.text(error)
        }
    }
}

extension CityPost {
    /// Статус для автора: «На проверке» / «Отклонено: причина» / «Скрыт» / nil (опубликован).
    var statusLine: String? {
        switch status ?? "published" {
        case "pending": return "На проверке"
        case "rejected":
            let r = (rejectReason ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return r.isEmpty ? "Отклонено" : "Отклонено: \(r)"
        case "hidden": return "Скрыт модератором"
        default: return nil
        }
    }
}

struct CityFeedView: View {
    @StateObject private var vm = CityFeedViewModel()
    @State private var sheet: CityFeedSheet?
    @State private var deleteTarget: CityPost?
    @State private var showDeleteDialog = false

    var body: some View {
        List {
            if vm.disabled {
                EmptyView()
            } else {
                if let err = vm.error {
                    Text(err).font(.footnote).foregroundColor(Brand.red)
                        .listRowBackground(Brand.card)
                }
                if let st = vm.stats {
                    statsSection(st)
                }
                Section("Мои посты") {
                    ForEach(vm.posts) { post in
                        postLink(post)
                            .listRowBackground(Brand.card)
                            .onAppear { loadMoreIfLast(post) }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Brand.bg.ignoresSafeArea())
        .refreshable { await vm.load() }
        .listState(vm.state,
                   isEmpty: vm.disabled || (vm.posts.isEmpty && vm.stats == nil),
                   emptyIcon: vm.disabled ? "nosign" : "text.bubble",
                   emptyTitle: vm.disabled ? CityErr.disabledText : "Постов пока нет",
                   emptySubtitle: vm.disabled ? nil : "Расскажите горожанам о новинках и акциях",
                   retry: { Task { await vm.load() } })
        .navigationTitle("Лента города")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                if !vm.disabled && vm.stats != nil {
                    Button { tapNew() } label: { Image(systemName: "plus") }
                }
            }
        }
        .sheet(item: $sheet) { s in sheetView(s) }
        .confirmationDialog("Удалить пост?", isPresented: $showDeleteDialog, titleVisibility: .visible) {
            Button("Удалить", role: .destructive) { confirmDelete() }
            Button("Отмена", role: .cancel) { deleteTarget = nil }
        }
        .task { await vm.load() }
    }

    // ── Разделы ─────────────────────────────────────────────────────────────
    @ViewBuilder
    private func statsSection(_ st: CityStats) -> some View {
        Section {
            HStack {
                Label("Подписчики", systemImage: "person.2")
                Spacer()
                Text("\(st.followersCount ?? 0)").foregroundColor(Brand.muted)
            }
            HStack {
                Text("Опубликовано \(st.postsPublished ?? 0) · на проверке \(st.postsPending ?? 0) · отклонено \(st.postsRejected ?? 0)")
                    .font(.footnote).foregroundColor(Brand.muted)
            }
            if st.canPost == false, let reason = st.cannotPostReason, !reason.isEmpty {
                Text(reason).font(.footnote).foregroundColor(Brand.red)
            }
        }
        .listRowBackground(Brand.card)
    }

    private func postLink(_ post: CityPost) -> some View {
        NavigationLink {
            CityCommentsView(post: post)
        } label: {
            CityPostRow(post: post)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if post.canDelete ?? true {
                Button(role: .destructive) { askDelete(post) } label: { Label("Удалить", systemImage: "trash") }
            }
            if post.canEdit == true {
                Button { sheet = .edit(post) } label: { Label("Изменить", systemImage: "pencil") }
                    .tint(Brand.accent)
            }
        }
        .contextMenu {
            if post.canEdit == true {
                Button { sheet = .edit(post) } label: { Label("Изменить", systemImage: "pencil") }
            }
            if post.canDelete ?? true {
                Button(role: .destructive) { askDelete(post) } label: { Label("Удалить", systemImage: "trash") }
            }
        }
    }

    @ViewBuilder
    private func sheetView(_ s: CityFeedSheet) -> some View {
        switch s {
        case .rules:
            CityRulesView(rules: vm.stats?.rules) {
                let err = await vm.acceptRules()
                if err == nil { sheet = .create }
                return err
            }
        case .create:
            CityPostEditView(post: nil, topics: vm.stats?.topics ?? [],
                             onSaved: { Task { await vm.load() } },
                             onRulesNeeded: { showRulesAgain() })
        case .edit(let p):
            CityPostEditView(post: p, topics: vm.stats?.topics ?? [],
                             onSaved: { Task { await vm.load() } },
                             onRulesNeeded: { showRulesAgain() })
        }
    }

    // ── Действия ────────────────────────────────────────────────────────────
    private func tapNew() {
        guard let st = vm.stats else { return }
        if st.canPost == false {
            vm.error = st.cannotPostReason ?? "Сейчас публиковать нельзя"
            return
        }
        vm.error = nil
        sheet = st.rulesAccepted == false ? .rules : .create
    }

    private func showRulesAgain() {
        sheet = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { sheet = .rules }
    }

    private func askDelete(_ post: CityPost) {
        deleteTarget = post
        showDeleteDialog = true
    }

    private func confirmDelete() {
        guard let post = deleteTarget else { return }
        deleteTarget = nil
        Task { await vm.delete(post) }
    }

    private func loadMoreIfLast(_ post: CityPost) {
        guard let last = vm.posts.last, last.id == post.id else { return }
        Task { await vm.loadMore() }
    }
}

// ── Строка поста ────────────────────────────────────────────────────────────
struct CityPostRow: View {
    let post: CityPost

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let line = post.statusLine {
                Text(line)
                    .font(.caption.weight(.bold))
                    .foregroundColor(post.status == "pending" ? Brand.amber : Brand.red)
            }
            if let label = post.topicLabel, !label.isEmpty {
                Text(label).font(.caption).foregroundColor(Brand.accent)
            }
            Text(post.text ?? "")
                .font(.subheadline)
                .foregroundColor(Brand.text)
                .lineLimit(4)
            if let pl = post.placeLine {
                Text(pl).font(.caption).foregroundColor(Brand.muted)
            }
            if let ol = post.outageLine {
                Text(ol).font(.caption.weight(.bold)).foregroundColor(Brand.text)
            }
            photosStrip
            if let poll = post.poll, let options = poll.options, !options.isEmpty {
                let tail: String = (poll.closed ?? false) ? " · завершён" : ""
                Text("Опрос: \(options.count) вариантов · голосов \(poll.totalVotes ?? 0)\(tail)")
                    .font(.caption).foregroundColor(Brand.muted)
            }
            HStack(spacing: 14) {
                Label("\(post.likesCount ?? 0)", systemImage: "heart")
                Label("\(post.commentsCount ?? 0)", systemImage: "bubble.left")
                Spacer()
                Text(DateFmt.short(post.createdAt))
            }
            .font(.caption)
            .foregroundColor(Brand.muted)
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private var photosStrip: some View {
        let list = post.photos ?? []
        if !list.isEmpty {
            HStack(spacing: 6) {
                ForEach(list) { ph in
                    CityThumb(url: API.imageURL(ph.thumb ?? ph.card))
                }
            }
        }
    }
}

struct CityThumb: View {
    let url: URL?
    var side: CGFloat = 56

    var body: some View {
        CachedAsyncImage(url: url, maxPixel: 256) { phase in
            if let img = phase.image {
                img.resizable().scaledToFill()
            } else {
                Brand.chip
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

// ── Правила перед первым постом ────────────────────────────────────────────
struct CityRulesView: View {
    let rules: CityRules?
    /// Возвращает текст ошибки или nil, если правила приняты.
    let onAccept: @MainActor () async -> String?
    @Environment(\.dismiss) private var dismiss
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(rules?.title ?? "Правила ленты «Мой город»")
                        .font(.title3.weight(.bold))
                        .foregroundColor(Brand.text)
                    Text(rulesText)
                        .font(.subheadline)
                        .foregroundColor(Brand.text)
                    if let err = error {
                        Text(err).font(.footnote).foregroundColor(Brand.red)
                    }
                    Button { accept() } label: {
                        Text(busy ? "Подождите…" : "Принимаю")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Brand.accent)
                    .disabled(busy)
                }
                .padding(16)
            }
            .background(Brand.bg.ignoresSafeArea())
            .navigationTitle("Правила")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Закрыть") { dismiss() }
                }
            }
        }
    }

    private var rulesText: AttributedString {
        let raw = rules?.text ?? "Будьте вежливы. Ссылки, мат, реклама и спам в ленте запрещены."
        let opts = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: raw, options: opts)) ?? AttributedString(raw)
    }

    private func accept() {
        guard !busy else { return }
        busy = true
        error = nil
        Task { @MainActor in
            let err = await onAccept()
            busy = false
            error = err
        }
    }
}
