import SwiftUI
import UIKit

// ============================================================================
//  ЭДО: окна карточки — ответ поставщику (облачная подпись), ожидание подписи,
//  приход на склад, сопоставление позиции с каталогом.
// ============================================================================

// ── Ответ поставщику ─────────────────────────────────────────────────────────

/// «Принять» (accept) или «Отказать в подписи» (reject) облачной подписью.
struct EdoReplySheet: View {
    @ObservedObject var vm: EdoDocModel
    let action: String
    @Environment(\.dismiss) private var dismiss
    @State private var comment = ""
    @State private var error: String?
    @State private var sending = false
    @State private var codesTitle: String?
    @State private var codesMessage = ""

    private var isReject: Bool { action == "reject" }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if let d = vm.detail {
                        Text(docLine(d))
                            .font(.subheadline)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if !isReject {
                        Text("Подпись — ваша облачная подпись: подтвердите её в приложении оператора на телефоне. Ответ получит поставщик.")
                            .font(.footnote)
                            .foregroundColor(Brand.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .listRowBackground(Brand.card)

                if !isReject, let d = vm.detail, (d.doc.codesCount ?? 0) > 0 {
                    Section {
                        Text(codesLine(d.codes))
                            .font(.footnote)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Сверить коды") { vm.sheet = .codes }
                    }
                    .listRowBackground(Brand.card)
                }

                Section {
                    TextField(isReject ? "Причина (увидит поставщик)" : "Комментарий (необязательно)",
                              text: $comment, axis: .vertical)
                        .lineLimit(2...5)
                } header: {
                    Text(isReject ? "Причина" : "Комментарий")
                }
                .listRowBackground(Brand.card)

                if let e = error {
                    Section {
                        Text(e).font(.footnote).foregroundColor(Brand.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .listRowBackground(Brand.card)
                }

                Section {
                    Button(role: isReject ? ButtonRole.destructive : nil) { send(confirmCodes: false) } label: {
                        HStack {
                            Spacer()
                            if sending { ProgressView() }
                            Text(isReject ? "Отказать и подписать" : "Принять и подписать").font(.headline)
                            Spacer()
                        }
                    }
                    .disabled(sending || vm.busy)
                }
                .listRowBackground(Brand.card)
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Brand.bg.ignoresSafeArea())
            .navigationTitle(isReject ? "Отказать в подписи" : "Принять без расхождений")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { dismiss() }.disabled(sending)
                }
            }
            .interactiveDismissDisabled(sending)
            .confirmationDialog(codesTitle ?? "", isPresented: codesShown, titleVisibility: .visible) {
                Button("Всё равно подписать", role: .destructive) { send(confirmCodes: true) }
                Button("Вернуться к сверке") { vm.sheet = .codes }
                Button("Отмена", role: .cancel) {}
            } message: {
                Text(codesMessage)
            }
        }
    }

    private var codesShown: Binding<Bool> {
        Binding(get: { codesTitle != nil }, set: { if !$0 { codesTitle = nil } })
    }

    private func docLine(_ d: EdoDetail) -> String {
        let t = EdoLogic.title(kindLabel: d.doc.kindLabel, docNo: d.doc.docNo, docDate: d.doc.docDate)
        let who = d.doc.supplierName ?? ""
        return t + " · " + who + " · " + Money.rub(d.doc.totalGross)
    }

    private func codesLine(_ c: EdoCodeSummary?) -> String {
        let total = c?.total ?? 0, scanned = c?.scanned ?? 0, missing = c?.missing ?? 0, extra = c?.extra ?? 0
        var s = "Коды маркировки: \(total) · сверено \(scanned) · не нашлось \(missing) · лишних \(extra)"
        if scanned == 0 && extra == 0 { s += "\nСверка не проводилась." }
        return s
    }

    private func send(confirmCodes: Bool) {
        let text = comment.trimmingCharacters(in: .whitespacesAndNewlines)
        if isReject && text.count < 3 {
            error = "Напишите причину — её увидит поставщик."
            return
        }
        guard !sending else { return }
        sending = true
        error = nil
        Task { @MainActor in
            let r = await vm.reply(action: action, comment: text, confirmCodes: confirmCodes)
            sending = false
            switch r {
            case .started(let id):
                vm.sheet = .wait(id)
            case .done:
                vm.say("Ответ отправлен поставщику", error: false)
                dismiss()
            case .codesCheck(let title, let message):
                codesMessage = message
                codesTitle = title
            case .failed(let msg):
                error = msg
            }
        }
    }
}

// ── Ожидание облачной подписи ────────────────────────────────────────────────

/// Окно ожидания: опрос заявки каждые 3 с (каждый опрос продвигает подпись на сервере).
/// «Свернуть» — подпись дойдёт сама (сервер опрашивает оператора по расписанию).
struct EdoSignWaitSheet: View {
    let actionId: Int
    let onFinish: (String, Bool) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var action: EdoAction?
    @State private var pollNote: String?
    @State private var canceling = false
    @State private var finished = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                ProgressView().controlSize(.large)
                Text("Откройте приложение оператора на телефоне и подтвердите подпись. Можно закрыть окно — подпись дойдёт сама, статус обновится в списке.")
                    .font(.body)
                    .multilineTextAlignment(.center)
                    .foregroundColor(Brand.text)
                    .fixedSize(horizontal: false, vertical: true)
                if let s = stateText {
                    Text(s).font(.footnote).foregroundColor(Brand.muted)
                        .multilineTextAlignment(.center)
                        .accessibilityAddTraits(.updatesFrequently)
                }
                if let n = pollNote {
                    Text(n).font(.footnote).foregroundColor(Brand.amber)
                        .multilineTextAlignment(.center)
                }
                Spacer()
                Button(role: .destructive) { cancelSign() } label: {
                    HStack {
                        if canceling { ProgressView() }
                        Text("Отменить подпись")
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(canceling || action?.state == "sending")
                Button { dismiss() } label: {
                    Text("Свернуть").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(Brand.accent)
            }
            .padding(24)
            .background(Brand.bg.ignoresSafeArea())
            .navigationTitle("Подтвердите подпись на телефоне")
            .navigationBarTitleDisplayMode(.inline)
            .task { await poll() }
        }
    }

    private var stateText: String? {
        guard let a = action else { return nil }
        if a.state == "sending" { return "Подпись получена, отправляем поставщику…" }
        let left = a.expiresIn ?? 0
        if left > 0 { return "Осталось ждать до \((left + 59) / 60) мин" }
        return nil
    }

    private func poll() async {
        while !Task.isCancelled && !finished {
            do {
                if let a = try await API.shared.edoAction(id: actionId) {
                    action = a
                    pollNote = nil
                    if EdoLogic.isFinal(a.state) { finish(a); return }
                }
                try? await Task.sleep(nanoseconds: 3_000_000_000)
            } catch is CancellationError {
                return
            } catch {
                if pollIsFatal(error) {
                    pollNote = "Не получилось проверить: " + SellerNewErrors.text(error)
                    return
                }
                pollNote = "Не получилось проверить: " + SellerNewErrors.text(error) + ". Пробуем ещё…"
                try? await Task.sleep(nanoseconds: 5_000_000_000)
            }
        }
    }

    /// 403 (нет права) и 404 (заявки нет) повтором не лечатся — опрос прекращаем.
    private func pollIsFatal(_ error: Error) -> Bool {
        if let e = error as? APIDetailedError { return e.status == 403 || e.status == 404 }
        if let e = error as? APIError, case .http(let c) = e { return c == 403 || c == 404 }
        return false
    }

    private func finish(_ a: EdoAction) {
        guard !finished else { return }
        finished = true
        if a.state == "done" {
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            onFinish("Подписано и отправлено поставщику", true)
        } else if a.state == "canceled" {
            onFinish("Подпись отменена", false)
        } else {
            let e = a.error ?? ""
            onFinish(e.isEmpty ? "Подпись не выполнена" : e, false)
        }
        dismiss()
    }

    /// Сервер отменяет только prepared/signing; в другом состоянии вернёт текущее — не врём «отменена».
    private func handleCancelResult(_ a: EdoAction?) {
        guard let a = a else {
            pollNote = "Не удалось узнать, отменилась ли подпись. Проверяем…"
            return
        }
        action = a
        if a.state == "canceled" {
            guard !finished else { return }
            finished = true
            onFinish("Подпись отменена", false)
            dismiss()
        } else if EdoLogic.isFinal(a.state) {
            finish(a)
        } else {
            pollNote = "Отменить уже нельзя — подпись в работе. Ждём результат…"
        }
    }

    private func cancelSign() {
        guard !canceling else { return }
        canceling = true
        Task { @MainActor in
            do {
                let a = try await API.shared.edoCancelAction(id: actionId)
                handleCancelResult(a)
            } catch {
                pollNote = SellerNewErrors.text(error)
            }
            canceling = false
        }
    }
}

// ── Приход ───────────────────────────────────────────────────────────────────

@MainActor
final class EdoReceiptModel: ObservableObject {
    let docId: Int
    @Published var preview: EdoPreview?
    @Published var previewState: LoadState = .idle
    @Published var warehouses: [WarehouseInfo] = []
    @Published var warehouseId = 0
    @Published var priceBasis = "gross"
    @Published var post: Bool
    @Published var skipUnmapped = false
    @Published var acceptDiff = false
    @Published var sending = false
    @Published var error: String?
    @Published var ack: EdoReceiptAck?
    @Published var alreadyDone: String?
    /// Ключи этого окна: «Оприходовать» после обрыва уходит с тем же ключом — второй приход не создаётся.
    private let keys = IdempotencyKeys.form()
    private var previewGen = 0

    let canPost: Bool

    init(docId: Int) {
        self.docId = docId
        let can = Session.shared.can("documents.post")
        self.canPost = can
        self.post = can
    }

    func load() async {
        async let wh: Void = loadWarehouses()
        await loadPreview()
        await wh
    }

    private func loadWarehouses() async {
        if let list = try? await API.shared.warehouses() {
            warehouses = list
            if warehouseId == 0 { warehouseId = list.first(where: { $0.isDefault ?? false })?.warehouseId ?? 0 }
        }
    }

    func loadPreview() async {
        previewGen += 1
        let my = previewGen
        previewState = .loading
        do {
            let p = try await API.shared.edoReceiptPreview(id: docId, priceBasis: priceBasis)
            guard my == previewGen else { return }
            preview = p
            previewState = .loaded
        } catch is CancellationError {
            if my == previewGen { previewState = .idle }
        } catch {
            guard my == previewGen else { return }
            previewState = .failed(SellerNewErrors.text(error))
        }
    }

    var blocked: Bool { !(preview?.unconfirmedLines.isEmpty ?? true) }

    func send() async {
        guard !sending, ack == nil else { return }
        sending = true
        error = nil
        defer { sending = false }
        do {
            ack = try await API.shared.edoReceipt(id: docId, warehouseId: warehouseId, priceBasis: priceBasis,
                                                  post: post && canPost, skipUnmapped: skipUnmapped,
                                                  acceptDiff: acceptDiff, keys: keys)
        } catch is CancellationError {
        } catch {
            if let api = error as? APIError, api.isRetryable || api.isTimeout {
                self.error = "Связь прервалась — приход мог создаться. Нажмите «Оприходовать» ещё раз: повтор не создаст второй приход."
                return
            }
            let text = SellerNewErrors.text(error)
            if let e = error as? APIDetailedError, e.status == 409, e.extras["stock_document_id"] != nil {
                // Приход уже оформлен (в том числе нашим прошлым нажатием) — это успех.
                alreadyDone = text
                return
            }
            self.error = text
            if SellerNewErrors.code(error) == "receipt_diff" { await loadPreview() }
        }
    }
}

struct EdoReceiptSheet: View {
    let onDone: (String, Bool) -> Void
    private let title: String
    @StateObject private var rvm: EdoReceiptModel
    @Environment(\.dismiss) private var dismiss
    @State private var confirmSend = false

    init(detail: EdoDetail?, onDone: @escaping (String, Bool) -> Void) {
        self.onDone = onDone
        let d = detail?.doc
        let no = (d?.docNo ?? "").isEmpty ? "—" : (d?.docNo ?? "—")
        self.title = "Приход по " + (d?.kindLabel ?? "УПД") + " № " + no
        _rvm = StateObject(wrappedValue: EdoReceiptModel(docId: d?.id ?? 0))
    }

    var body: some View {
        NavigationStack {
            formView
                .background(Brand.bg.ignoresSafeArea())
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Отмена") { dismiss() }.disabled(rvm.sending)
                    }
                }
                .interactiveDismissDisabled(rvm.sending)
                .task { await rvm.load() }
                .onChange(of: rvm.ack != nil) { done in
                    if done, let a = rvm.ack { finish(EdoLogic.receiptDoneText(a), warn: a.posted != true) }
                }
                .onChange(of: rvm.alreadyDone) { text in
                    if let t = text { finish(t, warn: false) }
                }
        }
    }

    private func finish(_ text: String, warn: Bool) {
        onDone(text, warn)
        dismiss()
    }

    private var formView: some View {
        List {
            Section {
                previewContent
            } header: { Text("Итог") }
            .listRowBackground(Brand.card)

            Section {
                Picker("Закупочная цена", selection: $rvm.priceBasis) {
                    Text("с НДС").tag("gross")
                    Text("без НДС").tag("net")
                }
                .pickerStyle(.segmented)
                .onChange(of: rvm.priceBasis) { _ in Task { await rvm.loadPreview() } }
                if rvm.warehouses.count > 1 {
                    Picker("Склад", selection: $rvm.warehouseId) {
                        ForEach(rvm.warehouses) { w in Text(w.name ?? "Склад").tag(w.warehouseId) }
                    }
                }
                if rvm.canPost {
                    Toggle("Сразу провести (остатки изменятся)", isOn: $rvm.post)
                }
                if let p = rvm.preview, !p.unmappedLines.isEmpty {
                    Toggle("Пропустить несопоставленные строки", isOn: $rvm.skipUnmapped)
                }
                if (rvm.preview?.diffBlocking ?? false) || rvm.acceptDiff {
                    Toggle("Принимаю разницу из-за округления цены до копейки", isOn: $rvm.acceptDiff)
                }
            } header: {
                Text("Закупочная цена: с НДС — упрощённая система, без НДС — общая (НДС к вычету)")
            } footer: {
                Text(footerText)
            }
            .listRowBackground(Brand.card)

            if let e = rvm.error {
                Section {
                    Text(e).font(.footnote).foregroundColor(Brand.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .listRowBackground(Brand.card)
            }

            Section {
                Button { confirmSend = true } label: {
                    HStack {
                        Spacer()
                        if rvm.sending { ProgressView() }
                        Text("Оприходовать").font(.headline)
                        Spacer()
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(Brand.accent)
                .disabled(rvm.sending || rvm.preview == nil || rvm.blocked)
            }
            .listRowBackground(Color.clear)
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .confirmationDialog(confirmTitle, isPresented: $confirmSend, titleVisibility: .visible) {
            Button("Оприходовать") { sendNow() }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text(rvm.post && rvm.canPost ? "Остатки на складе изменятся." : "Остатки не изменятся, пока документ не проведён.")
        }
    }

    private var confirmTitle: String {
        rvm.post && rvm.canPost ? "Оприходовать и провести?" : "Сохранить приход черновиком?"
    }

    private var footerText: String {
        if !rvm.canPost { return "У вас нет права проводить документы — приход сохранится черновиком." }
        return rvm.post ? "Приход будет проведён: остатки на складе изменятся." : "Приход сохранится черновиком."
    }

    @ViewBuilder
    private var previewContent: some View {
        switch rvm.previewState {
        case .loading where rvm.preview == nil:
            HStack { ProgressView(); Text("Считаем итог…").font(.footnote).foregroundColor(Brand.muted) }
        case .failed(let msg) where rvm.preview == nil:
            ErrorBanner(message: msg) { Task { await rvm.loadPreview() } }
        default:
            if let p = rvm.preview {
                InfoRow(label: "Сумма по УПД", value: Money.rub(p.updTotal))
                InfoRow(label: "Сумма прихода", value: Money.rub(p.receiptTotal))
                if (p.diff ?? 0) != 0 {
                    InfoRow(label: "Разница", value: Money.rub(p.diff))
                }
                if !p.skippedLines.isEmpty {
                    InfoRow(label: "Пропущено строк", value: "\(p.skippedLines.count)")
                }
                ForEach(Array(p.warnings.enumerated()), id: \.offset) { _, w in
                    Text(w).font(.footnote).foregroundColor(Brand.amber)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Color.clear.frame(height: 0)
            }
        }
    }

    private func sendNow() {
        Task { @MainActor in await rvm.send() }
    }
}

// ── Сопоставление позиции ────────────────────────────────────────────────────

struct EdoMapSheet: View {
    let docId: Int
    let line: EdoLine
    let onDone: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var items: [EdoCandidate] = []
    @State private var loading = false
    @State private var loadError: String?
    @State private var factor: String
    @State private var remember = true
    @State private var error: String?
    @State private var saving = false
    @State private var searchGen = 0

    init(docId: Int, line: EdoLine, onDone: @escaping (String) -> Void) {
        self.docId = docId
        self.line = line
        self.onDone = onDone
        _factor = State(initialValue: line.map.map { EdoLogic.factorText($0.factor) } ?? "1")
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(line.name ?? "")
                        .font(.subheadline.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    Text(lineInfo)
                        .font(.footnote)
                        .foregroundColor(Brand.muted)
                }
                .listRowBackground(Brand.card)

                Section {
                    TextField("Сколько единиц товара в единице поставщика", text: $factor)
                        .keyboardType(.decimalPad)
                    Toggle("Запомнить для этого поставщика", isOn: $remember)
                } header: {
                    Text("Коэффициент")
                } footer: {
                    Text("Поставщик продаёт «упаковками по 12», а вы ведёте штуки — укажите 12. Принимается как есть — 1.")
                }
                .listRowBackground(Brand.card)

                if let e = error {
                    Section {
                        Text(e).font(.footnote).foregroundColor(Brand.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .listRowBackground(Brand.card)
                }

                Section {
                    candidatesContent
                } header: {
                    Text("Найти в каталоге и на складе")
                }
                .listRowBackground(Brand.card)

                if line.map != nil {
                    Section {
                        Button("Снять сопоставление", role: .destructive) { unmap() }
                            .disabled(saving)
                    }
                    .listRowBackground(Brand.card)
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Brand.bg.ignoresSafeArea())
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Название, артикул")
            .onChange(of: query) { _ in scheduleSearch() }
            .navigationTitle("Сопоставить позицию")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { dismiss() }.disabled(saving)
                }
            }
            .interactiveDismissDisabled(saving)
            .task { await search() }
        }
    }

    private var lineInfo: String {
        var parts: [String] = []
        if let c = line.code, !c.isEmpty { parts.append("код " + c) }
        if let g = line.gtin, !g.isEmpty { parts.append("GTIN " + g) }
        parts.append(EdoLogic.qty(line.qty) + " " + (line.unit ?? ""))
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private var candidatesContent: some View {
        if loading && items.isEmpty {
            HStack { ProgressView(); Text("Ищем…").font(.footnote).foregroundColor(Brand.muted) }
        } else if let e = loadError, items.isEmpty {
            Text(e).font(.footnote).foregroundColor(Brand.red)
        } else if items.isEmpty {
            Text("Ничего не найдено — измените запрос или создайте товар в кабинете.")
                .font(.footnote).foregroundColor(Brand.muted)
        } else {
            ForEach(items) { c in
                Button { pick(c) } label: { candidateRow(c) }
                    .disabled(saving)
            }
        }
    }

    private func candidateRow(_ c: EdoCandidate) -> some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text(c.name ?? "").font(.subheadline).foregroundColor(Brand.text)
                Text(candidateInfo(c)).font(.caption).foregroundColor(Brand.muted)
            }
            Spacer()
            Text("\(c.score ?? 0)%").font(.caption).foregroundColor(Brand.muted)
        }
        .accessibilityElement(children: .combine)
    }

    private func candidateInfo(_ c: EdoCandidate) -> String {
        var parts: [String] = [c.kind == "ingredient" ? "ингредиент" : "товар"]
        if let u = c.unit, !u.isEmpty { parts.append(u) }
        if let a = c.article, !a.isEmpty { parts.append("арт. " + a) }
        if let b = c.barcode, !b.isEmpty { parts.append(b) }
        return parts.joined(separator: " · ")
    }

    private func scheduleSearch() {
        searchGen += 1
        let my = searchGen
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard my == searchGen else { return }
            await search()
        }
    }

    private func search() async {
        searchGen += 1
        let my = searchGen
        loading = true
        defer { if my == searchGen { loading = false } }
        do {
            let list = try await API.shared.edoCandidates(id: docId, lineId: line.id,
                                                         query: query.trimmingCharacters(in: .whitespaces))
            guard my == searchGen else { return }
            items = list
            loadError = nil
        } catch is CancellationError {
        } catch {
            guard my == searchGen else { return }
            loadError = SellerNewErrors.text(error)
        }
    }

    private func pick(_ c: EdoCandidate) {
        guard !saving, let kind = c.kind, let target = c.targetId else { return }
        guard let f = EdoLogic.factorInput(factor) else {
            error = "Коэффициент — положительное число, например 1 или 0.5"
            return
        }
        saving = true
        error = nil
        Task { @MainActor in
            do {
                try await API.shared.edoMap(id: docId, lineId: line.id, kind: kind, itemId: target,
                                            factor: f, remember: remember)
                saving = false
                onDone("Сопоставлено: " + (c.name ?? ""))
                dismiss()
            } catch {
                saving = false
                self.error = SellerNewErrors.text(error)
            }
        }
    }

    private func unmap() {
        guard !saving else { return }
        saving = true
        error = nil
        Task { @MainActor in
            do {
                try await API.shared.edoUnmap(id: docId, lineId: line.id)
                saving = false
                onDone("Сопоставление снято")
                dismiss()
            } catch {
                saving = false
                self.error = SellerNewErrors.text(error)
            }
        }
    }
}
