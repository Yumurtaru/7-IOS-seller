import SwiftUI

// ============================================================================
//  Круг Н (П-103): переписка заведения с покупателем (GET/POST
//  /api/seller/shop-threads/{id}/messages). Механика — как OrderChatView:
//  опрос after_id 5 с (после минуты тишины — 10 с), pollNow по push, возврат в
//  приложение — сразу запрос, в фоне не опрашиваем. Отправка — с client_id
//  (тот же текст после обрыва уходит с тем же ключом, дубля нет).
//  У своих сообщений — имя сотрудника (sender_name). Блок / жалоба — меню «⋯».
// ============================================================================

@MainActor
final class BuyerChatViewModel: ObservableObject {
    @Published private(set) var messages: [ShopChatMessage] = []
    @Published private(set) var thread: ShopChatThread?
    @Published private(set) var state: LoadState = .idle
    @Published private(set) var hasMore = false
    @Published private(set) var loadingOlder = false
    @Published var draft = ""
    @Published var sendError: String?
    @Published private(set) var isSending = false
    @Published private(set) var busyAction = false
    /// Ошибка блока/жалобы — окном.
    @Published var actionError: String?
    /// Подтверждение («Жалоба отправлена») — строкой над полем ввода.
    @Published private(set) var notice: String?

    let threadId: Int
    /// Переписка, которая сейчас на экране и в активном приложении (AppDelegate.willPresent: баннер не нужен).
    static weak var liveOnScreen: BuyerChatViewModel?

    private var pollTask: Task<Void, Never>?
    private var paused = false
    /// Ключ повтора: текст, который уходит сейчас, и его client_id.
    private var pendingText: String?
    private var pendingClientId: String?
    private var readSentUpTo = 0
    /// Последний id, полученный загрузкой/опросом (ответ отправки не в счёт): опрос идёт от него,
    /// иначе сообщение покупателя, пришедшее между опросом и нашей отправкой, пропадёт.
    private var syncedUpTo = 0

    init(threadId: Int) {
        self.threadId = threadId
    }

    /// Push пришёл, пока переписка открыта: забрать новое сразу.
    func pollNow() { Task { [weak self] in await self?.loadNew() } }

    func start() async {
        paused = false
        Self.liveOnScreen = self
        if syncedUpTo > 0 {
            // Повторный показ: подгруженные ранние страницы не теряем, дочитываем новое.
            await loadNew()
        } else {
            state = .loading
            await loadInitial()
        }
        guard !Task.isCancelled, !paused else { return }
        startPolling(immediate: false)
    }

    /// Первые 12 тихих опросов — раз в 5 с, дальше раз в 10 с; новое сообщение снова даёт 5 с.
    private func startPolling(immediate: Bool) {
        pollTask?.cancel()
        let task: Task<Void, Never> = Task { [weak self] in
            var quiet = 0
            var lastSeen = self?.syncedUpTo ?? 0
            var first = immediate
            while !Task.isCancelled {
                if !first {
                    try? await Task.sleep(nanoseconds: quiet < 12 ? 5_000_000_000 : 10_000_000_000)
                }
                first = false
                if Task.isCancelled { return }
                guard let self else { return }
                await self.loadNew()
                let now = self.syncedUpTo
                if now != lastSeen { lastSeen = now; quiet = 0 } else { quiet += 1 }
            }
        }
        pollTask = task
    }

    /// Вернулись в приложение: сразу забираем новое и снова опрашиваем часто.
    func resume() {
        paused = false
        Self.liveOnScreen = self
        guard state != .idle, state != .loading else { return }
        startPolling(immediate: true)
    }

    func stop() {
        paused = true
        if Self.liveOnScreen === self { Self.liveOnScreen = nil }
        pollTask?.cancel()
        pollTask = nil
    }

    func reload() async {
        state = .loading
        await loadInitial()
        if !Task.isCancelled, !paused, pollTask == nil { startPolling(immediate: false) }
    }

    private func loadInitial() async {
        do {
            let page = try await API.shared.shopChatMessages(threadId: threadId)
            messages = page.items.sorted { $0.id < $1.id }
            syncedUpTo = messages.last?.id ?? 0
            hasMore = page.hasMore
            if let t = page.thread { thread = t }
            state = .loaded
            await markReadIfNeeded()
        } catch is CancellationError {
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    private func loadNew() async {
        guard !paused else { return }
        guard syncedUpTo > 0 else {
            // Переписка пока пуста (или первая загрузка не удалась) — берём заново.
            if state != .loading { await loadInitial() }
            return
        }
        // Дочитываем страницами по 100 до конца; /read — только после полного прохода.
        var rounds = 0
        while rounds < 20 {
            rounds += 1
            guard let page = try? await API.shared.shopChatMessages(threadId: threadId, afterId: syncedUpTo, limit: 100) else { return }
            if let t = page.thread { thread = t }
            merge(page.items)
            let top = page.items.map { $0.id }.max() ?? 0
            if top > syncedUpTo { syncedUpTo = top }
            if !page.hasMore || top == 0 { break }
        }
        // Свои сообщения ещё не прочитаны покупателем — перечитываем последнюю страницу и обновляем по id
        // (отметка «прочитано» приходит только в уже известных сообщениях).
        if messages.contains(where: { $0.mine && !$0.read }),
           let page = try? await API.shared.shopChatMessages(threadId: threadId) {
            if let t = page.thread { thread = t }
            merge(page.items)
        }
        await markReadIfNeeded()
    }

    /// Опрос и отправка могут дозапросить одно и то же: известные сообщения обновляем по id
    /// (например, «прочитано»), новых — добавляем.
    private func merge(_ fresh: [ShopChatMessage]) {
        guard !fresh.isEmpty else { return }
        var byId: [Int: ShopChatMessage] = [:]
        for m in messages { byId[m.id] = m }
        var changed = false
        for m in fresh {
            if let old = byId[m.id] {
                if old != m { byId[m.id] = m; changed = true }
            } else {
                byId[m.id] = m; changed = true
            }
        }
        if changed { messages = byId.values.sorted { $0.id < $1.id } }
    }

    /// Показанные сообщения покупателя отмечаем прочитанными (только пока экран виден).
    private func markReadIfNeeded() async {
        guard !paused else { return }
        guard let lastBuyer = messages.last(where: { !$0.mine }) else { return }
        let hasUnread = (thread?.unread ?? 0) > 0
        guard lastBuyer.id > readSentUpTo || hasUnread else { return }
        do {
            try await API.shared.markShopChatRead(threadId: threadId)
            readSentUpTo = Swift.max(readSentUpTo, lastBuyer.id)
            thread?.unread = 0
            BuyerMessagesUnreadStore.shared.forceRefresh()
        } catch {
            // Не отметилось — следующий опрос повторит.
        }
    }

    /// Более ранние сообщения (кнопка «Показать ранние»).
    func loadOlder() async {
        guard hasMore, !loadingOlder, let firstId = messages.first?.id else { return }
        loadingOlder = true
        defer { loadingOlder = false }
        guard let page = try? await API.shared.shopChatMessages(threadId: threadId, beforeId: firstId) else { return }
        let known = Set(messages.map { $0.id })
        let older = page.items.filter { !known.contains($0.id) }
        messages = older + messages
        hasMore = page.hasMore
    }

    var canWrite: Bool { thread?.canWrite ?? true }

    func send() async {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isSending, canWrite else { return }
        isSending = true
        sendError = nil
        notice = nil
        defer { isSending = false }
        let cid: String
        if pendingText == text, let k = pendingClientId {
            cid = k
        } else {
            cid = UUID().uuidString.lowercased()
            pendingText = text
            pendingClientId = cid
        }
        do {
            let res = try await API.shared.sendShopChatMessage(threadId: threadId, text: text, clientId: cid)
            pendingText = nil
            pendingClientId = nil
            if let t = res.thread { thread = t }
            if let m = res.message { merge([m]) }
            // Отправленное убираем из начала поля, допечатанное после — оставляем.
            let rest = draft.drop { $0.isWhitespace || $0.isNewline }
            if rest.hasPrefix(text) {
                draft = String(rest.dropFirst(text.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            await loadNew()
        } catch {
            sendError = error.localizedDescription
            // Ответ сервера получен (отказ) — ключ не нужен; обрыв/5xx — повтор пойдёт с тем же ключом.
            if !Self.keepKey(error) {
                pendingText = nil
                pendingClientId = nil
                // Закрыли/заблокировали, пока писали — перечитываем состояние переписки.
                await loadNew()
            }
        }
    }

    private static func keepKey(_ error: Error) -> Bool {
        if let e = error as? APIError { return e.isRetryable || e.isTimeout }
        if let d = error as? APIDetailedError { return d.status >= 500 }
        return false
    }

    /// Заблокировать / разблокировать покупателя.
    func setBlocked(_ on: Bool) async {
        guard !busyAction else { return }
        busyAction = true
        notice = nil
        defer { busyAction = false }
        do {
            let r = try await API.shared.blockShopChat(threadId: threadId, on: on)
            // Состояние берём из ответа, остальное сверит ближайший опрос.
            if var t = thread {
                t.blockedByMe = r.blockedByMe ?? on
                t.canWrite = r.canWrite ?? !on
                if t.canWrite { t.closedReason = nil } else if t.blockedByMe { t.closedReason = "blocked_by_me" }
                thread = t
            }
            if let page = try? await API.shared.shopChatMessages(threadId: threadId, afterId: syncedUpTo, limit: 1),
               let t = page.thread {
                thread = t
            }
        } catch {
            actionError = error.localizedDescription
        }
    }

    /// reason: spam | fraud | abuse | other.
    func report(_ reason: String) async {
        guard !busyAction else { return }
        busyAction = true
        notice = nil
        defer { busyAction = false }
        do {
            try await API.shared.reportShopChat(threadId: threadId, reason: reason)
            notice = "Жалоба отправлена"
        } catch {
            actionError = error.localizedDescription
        }
    }
}

struct BuyerChatView: View {
    @StateObject private var vm: BuyerChatViewModel
    @Environment(\.scenePhase) private var scenePhase
    private let titleHint: String
    @State private var confirmBlock = false
    @State private var showReport = false
    /// Экран виден (вкладка «Ещё» держит его в стеке и когда он скрыт).
    @State private var onScreen = false

    init(threadId: Int, titleHint: String = "") {
        _vm = StateObject(wrappedValue: BuyerChatViewModel(threadId: threadId))
        self.titleHint = titleHint
    }

    private var title: String {
        if let t = vm.thread { return t.displayName }
        return titleHint.isEmpty ? "Покупатель" : titleHint
    }

    var body: some View {
        VStack(spacing: 0) {
            BuyerChatMessageList(vm: vm)
            if let n = vm.notice {
                Text(n)
                    .font(.caption)
                    .foregroundColor(Brand.green)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)
            }
            if let reason = vm.thread?.closedText {
                BuyerChatClosedBar(text: reason)
            } else {
                BuyerChatComposer(vm: vm)
            }
        }
        .background(Brand.bg.ignoresSafeArea())
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) { menu }
        }
        .onAppear { onScreen = true }
        .task { await vm.start() }
        .onDisappear {
            onScreen = false
            vm.stop()
        }
        // В фоне не опрашиваем; вернулись — сразу дозапрос.
        .onChange(of: scenePhase) { phase in
            if phase == .background { vm.stop() } else if phase == .active, onScreen { vm.resume() }
        }
        .errorAlert($vm.actionError)
        .confirmationDialog("Заблокировать покупателя?", isPresented: $confirmBlock, titleVisibility: .visible) {
            Button("Заблокировать", role: .destructive) { runBlock(true) }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Покупатель не сможет писать заведению, пока вы его не разблокируете.")
        }
        .confirmationDialog("Пожаловаться на переписку", isPresented: $showReport, titleVisibility: .visible) {
            Button("Спам") { runReport("spam") }
            Button("Мошенничество") { runReport("fraud") }
            Button("Оскорбления") { runReport("abuse") }
            Button("Другое") { runReport("other") }
            Button("Отмена", role: .cancel) {}
        }
    }

    private var menu: some View {
        Menu {
            if vm.thread?.blockedByMe == true {
                Button("Разблокировать") { runBlock(false) }
            } else {
                Button("Заблокировать", role: .destructive) { confirmBlock = true }
            }
            Button("Пожаловаться") { showReport = true }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .disabled(vm.thread == nil || vm.busyAction)
        .accessibilityLabel("Действия с перепиской")
    }

    private func runBlock(_ on: Bool) {
        Task { @MainActor in await vm.setBlocked(on) }
    }

    private func runReport(_ reason: String) {
        Task { @MainActor in await vm.report(reason) }
    }
}

/// Лента сообщений: свои справа (с именем сотрудника), покупателя слева.
private struct BuyerChatMessageList: View {
    @ObservedObject var vm: BuyerChatViewModel
    @State private var nearBottom = true

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 8) {
                    if vm.hasMore {
                        Button { loadOlder(proxy) } label: {
                            Text(vm.loadingOlder ? "Загрузка…" : "Показать ранние")
                                .font(.footnote.weight(.semibold))
                                .foregroundColor(Brand.accent)
                        }
                        .disabled(vm.loadingOlder)
                        .padding(.vertical, 4)
                    }
                    ForEach(Array(vm.messages.enumerated()), id: \.element.id) { idx, msg in
                        BuyerChatBubble(msg: msg)
                            .id(msg.id)
                            .onAppear { if idx >= vm.messages.count - 2 { nearBottom = true } }
                            .onDisappear { if idx >= vm.messages.count - 2 { nearBottom = false } }
                    }
                }
                .padding(12)
            }
            .onChange(of: vm.messages.count) { _ in
                if let last = vm.messages.last, nearBottom || last.mine {
                    withAnimation { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }
        }
        .listState(vm.state, isEmpty: vm.messages.isEmpty,
                   emptyIcon: "bubble.left.and.bubble.right",
                   emptyTitle: "Сообщений пока нет",
                   emptySubtitle: nil,
                   retry: { Task { await vm.reload() } })
    }

    private func loadOlder(_ proxy: ScrollViewProxy) {
        let anchor = vm.messages.first?.id
        Task { @MainActor in
            await vm.loadOlder()
            if let anchor { proxy.scrollTo(anchor, anchor: .top) }
        }
    }
}

private struct BuyerChatBubble: View {
    let msg: ShopChatMessage

    var body: some View {
        HStack {
            if msg.mine { Spacer(minLength: 48) }
            VStack(alignment: .leading, spacing: 3) {
                if msg.mine, let name = msg.senderName, !name.isEmpty {
                    Text(name)
                        .font(.caption2.weight(.semibold))
                        .foregroundColor(.white.opacity(0.85))
                }
                Text(msg.text)
                    .font(.subheadline)
                    .foregroundColor(msg.mine ? .white : Brand.text)
                Text(metaText)
                    .font(.caption2)
                    .foregroundColor(msg.mine ? .white.opacity(0.7) : Brand.muted)
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(msg.mine ? Brand.accent : Brand.card)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            if !msg.mine { Spacer(minLength: 48) }
        }
    }

    private var metaText: String {
        let time = DateFmt.short(msg.createdAt)
        if msg.mine && msg.read { return "\(time) · прочитано" }
        return time
    }
}

/// Писать нельзя (закрыто или блок): вместо поля ввода — причина.
private struct BuyerChatClosedBar: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.footnote)
            .foregroundColor(Brand.muted)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(12)
            .background(Brand.card)
    }
}

private struct BuyerChatComposer: View {
    @ObservedObject var vm: BuyerChatViewModel

    /// Длина так, как её считает сервер (не больше 2000 символов).
    private var draftLength: Int {
        vm.draft.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.count
    }

    private var sendDisabled: Bool {
        vm.isSending || draftLength == 0 || draftLength > 2000
    }

    var body: some View {
        VStack(spacing: 4) {
            if let err = vm.sendError {
                Text(err).font(.caption).foregroundColor(Brand.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
            }
            if draftLength >= 1800 {
                Text("\(draftLength) / 2000")
                    .font(.caption)
                    .foregroundColor(draftLength > 2000 ? Brand.red : Brand.muted)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.horizontal, 12)
            }
            HStack(spacing: 8) {
                TextField("Сообщение…", text: $vm.draft, axis: .vertical)
                    .lineLimit(1...4)
                    .padding(10)
                    .background(Brand.chip)
                    .clipShape(RoundedRectangle(cornerRadius: 18))
                Button { sendTapped() } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 30))
                        .foregroundColor(sendDisabled ? Brand.muted : Brand.accent)
                }
                .disabled(sendDisabled)
                .accessibilityLabel("Отправить")
            }
            .padding(12)
        }
        .background(Brand.card)
    }

    private func sendTapped() {
        Task { @MainActor in await vm.send() }
    }
}
