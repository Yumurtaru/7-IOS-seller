import SwiftUI

// ============================================================================
//  ЭДО: карточка входящего УПД/УКД — GET /api/seller/edo/documents/{id}.
//  С телефона: сопоставление позиций, сверка кодов камерой, «Оприходовать»,
//  «Принять» / «Отказать в подписи» облачной подписью (подтверждение в
//  приложении оператора, сервер подписывает сам — браузер не нужен).
//  Подпись в браузере (КриптоПро), расхождения, уточнение, создание товара,
//  печать — «Открыть в кабинете».
// ============================================================================

/// Что открыто поверх карточки (один лист за раз).
enum EdoDocSheet: Identifiable {
    case reply(String)
    case wait(Int)
    case receipt
    case codes
    case map(EdoLine)
    case web(URL)

    var id: String {
        switch self {
        case .reply(let a): return "reply-" + a
        case .wait(let n): return "wait-\(n)"
        case .receipt: return "receipt"
        case .codes: return "codes"
        case .map(let l): return "map-\(l.id)"
        case .web(let u): return "web-" + u.absoluteString
        }
    }
}

/// Итог «Принять» / «Отказать».
enum EdoReplyOutcome {
    case started(Int)
    case done
    case codesCheck(title: String, message: String)
    case failed(String)
}

@MainActor
final class EdoDocModel: ObservableObject {
    let docId: Int
    @Published var detail: EdoDetail?
    @Published var state: EdoState?
    @Published var loadState: LoadState = .idle
    @Published var busy = false
    @Published var message: String?
    @Published var messageIsError = false
    @Published var sheet: EdoDocSheet?
    private var gen = 0

    init(docId: Int, state: EdoState?) {
        self.docId = docId
        self.state = state
    }

    func load() async {
        gen += 1
        let my = gen
        if detail == nil { loadState = .loading }
        let needState = state == nil
        async let st = fetchState(needState)
        do {
            let d = try await API.shared.edoDocument(id: docId)
            let s = await st
            guard my == gen else { return }
            detail = d
            if let s { state = s }
            loadState = .loaded
        } catch is CancellationError {
            _ = await st
            if my == gen && loadState == .loading { loadState = .idle }
        } catch {
            let s = await st
            guard my == gen else { return }
            if let s { state = s }
            loadState = .failed(SellerNewErrors.text(error))
        }
    }

    /// Права и подписант (для «Принять») — если карточку открыли не из списка.
    private func fetchState(_ need: Bool) async -> EdoState? {
        guard need else { return nil }
        return try? await API.shared.edoState()
    }

    // ── Производные ─────────────────────────────────────────────────────────

    var hasReceipt: Bool {
        guard let r = detail?.receipt else { return false }
        return (r.status ?? "") != "cancelled"
    }

    var isClosed: Bool { ["canceled", "rejected"].contains(detail?.doc.status ?? "") }
    var isUkd: Bool { detail?.doc.kind == "ukd" }
    var editable: Bool { !hasReceipt && !isClosed }

    var signAvailability: EdoLogic.SignAvailability? {
        guard let d = detail, let st = state else { return nil }
        return EdoLogic.signAvailability(canReply: d.canReply ?? false, canSign: st.canSign ?? false,
                                         cloudSign: st.op?.capabilities?.cloudSign ?? false,
                                         signer: st.account?.signer)
    }

    var unmappedCount: Int {
        (detail?.lines ?? []).filter { $0.map == nil && $0.skipped != true }.count
    }

    // ── Действия ────────────────────────────────────────────────────────────

    func say(_ text: String, error: Bool) {
        message = text
        messageIsError = error
    }

    private func run(_ op: () async throws -> Void) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            try await op()
        } catch is CancellationError {
        } catch {
            say(SellerNewErrors.text(error), error: true)
        }
    }

    func refreshStatus() async {
        await run {
            let d = try await API.shared.edoRefresh(id: docId)
            detail = d
            say("Статус обновлён", error: false)
        }
    }

    func automap() async {
        await run {
            let r = try await API.shared.edoAutomap(id: docId)
            say("Сопоставлено: \(r.mapped ?? 0), осталось: \(r.left ?? 0)", error: false)
            await load()
        }
    }

    func skip(_ line: EdoLine, _ skipped: Bool) async {
        await run {
            try await API.shared.edoSkipLine(id: docId, lineId: line.id, skipped: skipped)
            await load()
        }
    }

    /// «Подтвердить ×K»: то же сопоставление с тем же коэффициентом.
    func confirmFactor(_ line: EdoLine) async {
        guard let m = line.map, let kind = m.kind, let target = m.targetId else { return }
        await run {
            try await API.shared.edoMap(id: docId, lineId: line.id, kind: kind, itemId: target,
                                        factor: m.factor ?? "1", remember: true)
            say("Коэффициент подтверждён", error: false)
            await load()
        }
    }

    /// Ответ поставщику облачной подписью. Повтор нажатия, пока ответ в работе, сервер
    /// не задваивает (вернёт ту же заявку).
    func reply(action: String, comment: String, confirmCodes: Bool) async -> EdoReplyOutcome {
        guard !busy else { return .failed("Подождите — предыдущее действие ещё выполняется") }
        busy = true
        defer { busy = false }
        do {
            let r = try await API.shared.edoReply(id: docId, action: action, comment: comment, confirmCodes: confirmCodes)
            guard let a = r.action else { await load(); return .done }
            if a.state == "done" { await load(); return .done }
            if EdoLogic.isActive(a.state), let id = a.actionId { return .started(id) }
            await load()
            return .failed((a.error ?? "").isEmpty ? "Подпись не выполнена" : (a.error ?? ""))
        } catch is CancellationError {
            return .failed("Действие прервано")
        } catch {
            let code = SellerNewErrors.code(error) ?? ""
            if SellerNewErrors.status(error) == 409 && (code == "codes_unchecked" || code == "codes_mismatch") {
                let title = code == "codes_unchecked" ? "Коды не сверены с фактом" : "Коды не совпали с фактом"
                return .codesCheck(title: title, message: SellerNewErrors.text(error))
            }
            if let api = error as? APIError, api.isRetryable || api.isTimeout {
                // Запрос мог дойти: перечитываем карточку — если подпись уже идёт, открываем ожидание.
                await load()
                if let a = detail?.action, EdoLogic.isActive(a.state), let id = a.actionId { return .started(id) }
                return .failed("Связь прервалась — ответ не отправлен. Проверьте интернет и попробуйте ещё раз.")
            }
            return .failed(SellerNewErrors.text(error))
        }
    }
}

struct EdoDocView: View {
    @StateObject private var vm: EdoDocModel

    init(docId: Int, state: EdoState?) {
        _vm = StateObject(wrappedValue: EdoDocModel(docId: docId, state: state))
    }

    var body: some View {
        List {
            if let d = vm.detail {
                if let m = vm.message {
                    Section {
                        Text(m).font(.footnote)
                            .foregroundColor(vm.messageIsError ? Brand.red : Brand.green)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .listRowBackground(Brand.card)
                }
                EdoDocHeader(detail: d)
                actionSection(d)
                linesSection(d)
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Brand.bg.ignoresSafeArea())
        .listState(vm.loadState, isEmpty: vm.detail == nil, emptyIcon: "doc.text",
                   emptyTitle: "Документ не найден", retry: { Task { await vm.load() } })
        .navigationTitle(navTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button { openCabinet() } label: { Image(systemName: "safari") }
                    .accessibilityLabel("Открыть в кабинете")
                    .accessibilityHint(EdoCabinet.hint)
            }
        }
        .refreshable { await vm.load() }
        .task { if vm.loadState == .idle { await vm.load() } }
        .sheet(item: $vm.sheet, onDismiss: { Task { await vm.load() } }) { s in
            sheetContent(s)
        }
    }

    private var navTitle: String {
        guard let d = vm.detail?.doc else { return "Документ ЭДО" }
        let n = (d.docNo ?? "").isEmpty ? "—" : (d.docNo ?? "—")
        return (d.kindLabel ?? "УПД") + " № " + n
    }

    private func openCabinet() {
        if let u = EdoCabinet.url(docId: vm.docId) { vm.sheet = .web(u) }
    }

    @ViewBuilder
    private func sheetContent(_ s: EdoDocSheet) -> some View {
        switch s {
        case .reply(let action):
            EdoReplySheet(vm: vm, action: action)
        case .wait(let id):
            EdoSignWaitSheet(actionId: id) { text, ok in
                vm.say(text, error: !ok)
            }
        case .receipt:
            EdoReceiptSheet(detail: vm.detail) { text, warn in
                vm.say(text, error: warn)
            }
        case .codes:
            EdoCodesSheet(docId: vm.docId, summary: vm.detail?.codes)
        case .map(let line):
            EdoMapSheet(docId: vm.docId, line: line) { text in
                vm.say(text, error: false)
            }
        case .web(let url):
            SafariView(url: url).ignoresSafeArea()
        }
    }

    // ── Действия ────────────────────────────────────────────────────────────

    @ViewBuilder
    private func actionSection(_ d: EdoDetail) -> some View {
        if let a = d.action, EdoLogic.isActive(a.state) {
            Section {
                Text("Ответ в работе: \(EdoLogic.actionLabel(a.action)) — ждём подтверждения подписи на телефоне.")
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Открыть ожидание") { if let id = a.actionId { vm.sheet = .wait(id) } }
            }
            .listRowBackground(Brand.card)
        } else if let a = d.action, ["failed", "expired"].contains(a.state ?? ""),
                  ["new", "needs_sign"].contains(d.doc.status ?? "") {
            Section {
                Text(failedText(a))
                    .font(.footnote)
                    .foregroundColor(Brand.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .listRowBackground(Brand.card)
        }
        Section {
            signButtons(d)
            if let url = externalURL(d) {
                Button { vm.sheet = .web(url) } label: {
                    Label("Открыть в Диадоке", systemImage: "arrow.up.forward.square")
                }
            }
            if !vm.isUkd && !vm.isClosed && !vm.hasReceipt {
                Button { vm.sheet = .receipt } label: {
                    Label("Оприходовать", systemImage: "shippingbox")
                }
            }
            if vm.hasReceipt, let r = d.receipt {
                InfoRow(label: "Приход", value: receiptText(r))
            }
            if (d.doc.codesCount ?? 0) > 0 {
                Button { vm.sheet = .codes } label: {
                    Label("Сверить коды (\(d.codes?.scanned ?? 0)/\(d.codes?.total ?? 0))", systemImage: "barcode.viewfinder")
                }
            }
            if d.doc.source == "diadoc" {
                Button { Task { await vm.refreshStatus() } } label: {
                    Label("Обновить статус", systemImage: "arrow.clockwise")
                }
            }
        } header: {
            Text("Действия")
        }
        .disabled(vm.busy)
        .listRowBackground(Brand.card)
        if vm.unmappedCount > 0 && vm.editable && !vm.isUkd {
            Section {
                Text("Не сопоставлено позиций: \(vm.unmappedCount) из \(d.lines.count)")
                    .font(.subheadline)
                Button { Task { await vm.automap() } } label: {
                    Label("Подобрать автоматически", systemImage: "wand.and.stars")
                }
                .disabled(vm.busy)
            }
            .listRowBackground(Brand.card)
        }
    }

    @ViewBuilder
    private func signButtons(_ d: EdoDetail) -> some View {
        let avail = vm.signAvailability
        if avail == .ok {
            Button { vm.sheet = .reply("accept") } label: {
                Label("Принять", systemImage: "checkmark.seal")
                    .font(.headline)
            }
            Button(role: .destructive) { vm.sheet = .reply("reject") } label: {
                Label("Отказать в подписи", systemImage: "xmark.seal")
            }
            Text("Принять с расхождениями и уточнение — в кабинете.")
                .font(.caption)
                .foregroundColor(Brand.muted)
        } else if let a = avail, let hint = EdoLogic.signHint(a) {
            VStack(alignment: .leading, spacing: 6) {
                // Подписант нужен серверу только для «принять»; отказать можно и без него.
                if a == .noSigner {
                    Button(role: .destructive) { vm.sheet = .reply("reject") } label: {
                        Label("Отказать в подписи", systemImage: "xmark.seal")
                    }
                }
                Text(hint)
                    .font(.footnote)
                    .foregroundColor(Brand.muted)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Открыть в кабинете") { openCabinet() }
                    .font(.footnote.weight(.semibold))
                    .buttonStyle(.borderless)
                    .accessibilityHint(EdoCabinet.hint)
            }
        }
    }

    private func failedText(_ a: EdoAction) -> String {
        let e = a.error ?? ""
        return "Последний ответ не отправлен: " + (e.isEmpty ? "ошибка" : e)
    }

    private func externalURL(_ d: EdoDetail) -> URL? {
        guard let s = d.externalUrl, !s.isEmpty,
              ["new", "needs_sign", "signing", "error"].contains(d.doc.status ?? "") else { return nil }
        return URL(string: s)
    }

    private func receiptText(_ r: EdoReceiptRef) -> String {
        let n = r.number ?? ""
        return r.status == "posted" ? n : n + " (черновик)"
    }

    // ── Позиции ─────────────────────────────────────────────────────────────

    private func linesSection(_ d: EdoDetail) -> some View {
        Section {
            ForEach(d.lines) { line in
                EdoLineRow(line: line, isUkd: vm.isUkd, editable: vm.editable && !vm.isUkd, busy: vm.busy,
                           onMap: { vm.sheet = .map(line) },
                           onSkip: { skipped in Task { await vm.skip(line, skipped) } },
                           onConfirm: { Task { await vm.confirmFactor(line) } })
            }
        } header: {
            Text("Позиции: \(d.lines.count)")
        }
        .listRowBackground(Brand.card)
    }
}

/// Шапка: номер, поставщик, суммы, статус, примечания.
struct EdoDocHeader: View {
    let detail: EdoDetail

    var body: some View {
        let d = detail.doc
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Text(EdoLogic.title(kindLabel: d.kindLabel, docNo: d.docNo, docDate: d.docDate))
                    .font(.headline)
                    .foregroundColor(Brand.text)
                    .accessibilityAddTraits(.isHeader)
                Text(supplierText)
                    .font(.footnote)
                    .foregroundColor(Brand.muted)
                    .fixedSize(horizontal: false, vertical: true)
                WrapHStack(spacing: 6, lineSpacing: 4) {
                    StatusBadge(text: d.statusLabel ?? (d.status ?? ""), color: EdoStatusStyle.color(d.status))
                    StatusBadge(text: d.source == "diadoc" ? "Диадок" : "из файла", color: Brand.muted)
                }
            }
            InfoRow(label: "Без НДС", value: Money.rub(d.totalNet))
            InfoRow(label: "НДС", value: Money.rub(d.totalVat))
            InfoRow(label: "Итого с НДС", value: Money.rub(d.totalGross))
            InfoRow(label: "Позиций", value: "\(d.linesCount ?? detail.lines.count)")
            if (d.codesCount ?? 0) > 0 {
                InfoRow(label: "Кодов маркировки", value: "\(d.codesCount ?? 0)")
            }
            notes
            refs
        }
        .listRowBackground(Brand.card)
    }

    private var supplierText: String {
        let d = detail.doc
        let name = (d.supplierName ?? "").isEmpty ? "Поставщик не указан" : (d.supplierName ?? "")
        var s = name + " · ИНН " + ((d.supplierInn ?? "").isEmpty ? "—" : (d.supplierInn ?? ""))
        if let k = d.supplierKpp, !k.isEmpty { s += " / КПП " + k }
        return s
    }

    @ViewBuilder
    private var notes: some View {
        let d = detail.doc
        if let n = d.statusNote, !n.isEmpty {
            Text(n).font(.footnote).foregroundColor(Brand.amber)
                .fixedSize(horizontal: false, vertical: true)
        }
        if d.status == "discrepancy" && d.source == "diadoc" {
            Text("В титул ушёл только код «принято с расхождениями». Описание расхождений и количества сохранены у нас — сообщите их поставщику отдельно (письмом или в Диадоке).")
                .font(.footnote).foregroundColor(Brand.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        if d.status == "error" {
            Text("Документ не удалось разобрать автоматически, остальные поступают как обычно. Откройте его в Диадоке.")
                .font(.footnote).foregroundColor(Brand.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        if let w = detail.warnings, !w.isEmpty {
            Text("Замечания разбора: \(w)").font(.caption).foregroundColor(Brand.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        if let signed = d.signedAt, !signed.isEmpty {
            Text(signedText(signed)).font(.footnote).foregroundColor(Brand.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func signedText(_ at: String) -> String {
        let d = detail.doc
        var s = EdoLogic.replyLabel(d.replyCode) + " " + DateFmt.short(at)
        if let who = d.signedByName, !who.isEmpty { s += ", " + who }
        s += EdoLogic.signMethodLabel(d.signMethod)
        if let note = d.replyNote, !note.isEmpty { s += "\nКомментарий: " + note }
        return s
    }

    private func parentText(_ p: EdoDocRef) -> String {
        "Корректирует: документ № " + (p.docNo ?? "—") + " от " + EdoLogic.dateRu(p.docDate)
    }

    private func childText(_ c: EdoDocRef) -> String {
        let kind = c.kind == "ukd" ? "УКД" : "УПД"
        let label = c.statusLabel ?? (c.status ?? "")
        return "Корректировка: " + kind + " № " + (c.docNo ?? "—") + " (" + label + ")"
    }

    @ViewBuilder
    private var refs: some View {
        if let p = detail.parent, (p.refId ?? 0) > 0 {
            NavigationLink {
                EdoDocView(docId: p.id, state: nil)
            } label: {
                Text(parentText(p))
                    .font(.footnote)
            }
        }
        ForEach(detail.children) { c in
            NavigationLink {
                EdoDocView(docId: c.id, state: nil)
            } label: {
                Text(childText(c))
                    .font(.footnote)
            }
        }
    }
}

/// Позиция документа: количество, цена, коды, сопоставление с каталогом.
struct EdoLineRow: View {
    let line: EdoLine
    let isUkd: Bool
    let editable: Bool
    let busy: Bool
    let onMap: () -> Void
    let onSkip: (Bool) -> Void
    let onConfirm: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("\(line.lineNo ?? 0). \(line.name ?? "")")
                .font(.subheadline.weight(.semibold))
                .foregroundColor(Brand.text)
                .fixedSize(horizontal: false, vertical: true)
            Text(qtyText)
                .font(.footnote)
                .foregroundColor(Brand.muted)
            if (line.codesCount ?? 0) > 0 {
                Text("Коды: \(line.codesScanned ?? 0) / \(line.codesCount ?? 0)")
                    .font(.footnote)
                    .foregroundColor(Brand.muted)
            }
            if !isUkd { mapBlock }
        }
        .padding(.vertical, 2)
    }

    private var qtyText: String {
        let unit = line.unit ?? ""
        if isUkd {
            return "Было \(EdoLogic.qty(line.qtyBefore)) → стало \(EdoLogic.qty(line.qty)) \(unit) · \(Money.rub(line.amountGross))"
        }
        return "\(EdoLogic.qty(line.qty)) \(unit) × \(Money.rub(line.price)) · \(Money.rub(line.amountGross))"
    }

    @ViewBuilder
    private var mapBlock: some View {
        if line.skipped == true {
            HStack(spacing: 10) {
                StatusBadge(text: "пропущена", color: Brand.muted)
                if editable {
                    Button("Вернуть") { onSkip(false) }
                        .buttonStyle(.borderless)
                        .disabled(busy)
                }
            }
        } else if let m = line.map {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(m.name ?? "(товар удалён)")
                        .font(.footnote.weight(.semibold))
                        .foregroundColor(Brand.text)
                    if m.missing == true { StatusBadge(text: "не найден", color: Brand.red) }
                }
                if !mapInfo(m).isEmpty {
                    Text(mapInfo(m)).font(.caption).foregroundColor(Brand.muted)
                }
                if m.check == true {
                    StatusBadge(text: "проверьте коэффициент", color: Brand.amber)
                        .accessibilityLabel("Проверьте коэффициент: единица в документе и единица товара различаются")
                }
                if editable {
                    HStack(spacing: 16) {
                        if m.check == true {
                            Button("Подтвердить ×\(EdoLogic.factorText(m.factor))") { onConfirm() }
                                .buttonStyle(.borderless)
                        }
                        Button("Изменить") { onMap() }
                            .buttonStyle(.borderless)
                    }
                    .font(.footnote.weight(.semibold))
                    .disabled(busy)
                }
            }
        } else {
            HStack(spacing: 16) {
                StatusBadge(text: "не сопоставлено", color: Brand.amber)
                if editable {
                    Button("Сопоставить") { onMap() }
                        .buttonStyle(.borderless)
                    Button("Пропустить") { onSkip(true) }
                        .buttonStyle(.borderless)
                        .accessibilityHint("Не оприходовать эту строку")
                }
            }
            .font(.footnote.weight(.semibold))
            .disabled(busy)
        }
    }

    private func mapInfo(_ m: EdoLineMap) -> String {
        var parts: [String] = []
        let by = EdoLogic.mapByLabel(m.by)
        if !by.isEmpty { parts.append(by) }
        let f = EdoLogic.factorText(m.factor)
        if f != "1" { parts.append("×" + f) }
        if let u = m.unit, !u.isEmpty { parts.append(u) }
        return parts.joined(separator: " · ")
    }
}
