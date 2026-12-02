import SwiftUI

// ============================================================================
//  Круг В: карточка ВСД («Меркурий»), гашение частично/возвратом, приход на склад.
//  GET /api/seller/vetis/docs/{id}; POST …/docs/clear (accept_all | partial | return_all);
//  POST …/docs/receipt. Гашение необратимо — перед отправкой подтверждение;
//  обрыв связи — «могло выполниться», карточка перечитывается.
// ============================================================================

/// Режим листа гашения (partial | return_all). id — режим: лист не пересоздаётся.
struct VetisClearMode: Identifiable {
    let mode: String
    var id: String { mode }
}

struct VetisDocView: View {
    let docId: Int
    @ObservedObject var store: VetisStore

    @State private var doc: VetisDoc?
    @State private var loadError: String?
    @State private var notice: VetisNote?
    @State private var error: String?
    @State private var askAccept = false
    @State private var clearMode: VetisClearMode?
    @State private var receiptTarget: VetisReceiptTarget?
    @State private var link: PayLink?

    var body: some View {
        List {
            if let d = doc {
                if let n = notice {
                    Section {
                        Text(n.text)
                            .font(.footnote.weight(.semibold))
                            .foregroundColor(n.tone.color)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .listRowBackground(Brand.card)
                }
                headSection(d)
                infoSection(d)
                actionsSection(d)
                receiptSection(d)
                if !d.ops.isEmpty { opsSection(d) }
                Section {
                    Button { openCabinet() } label: {
                        Label("Открыть в кабинете", systemImage: "safari")
                    }
                    .accessibilityHint(VetisLogic.cabinetHint)
                } footer: {
                    Text("Сопоставление с товарами, XML документа, складской журнал и правила автогашения — в кабинете.")
                }
                .listRowBackground(Brand.card)
            } else if let e = loadError {
                Section {
                    ErrorBanner(message: e, retry: { reload() })
                }
                .listRowBackground(Brand.card)
            } else {
                Section {
                    HStack { Spacer(); ProgressView(); Spacer() }
                }
                .listRowBackground(Brand.card)
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Brand.bg.ignoresSafeArea())
        .navigationTitle("ВСД")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        // Пока ВСД «отправляется в ВетИС» — перечитываем каждые 4 с (смена флага отменяет опрос).
        .task(id: doc?.isSending == true) { await pollWhileSending() }
        .refreshable { await load() }
        .errorAlert($error)
        .confirmationDialog("Принять ВСД полностью?", isPresented: $askAccept, titleVisibility: .visible) {
            Button("Принять и погасить") { acceptAll() }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text(acceptMessage)
        }
        .sheet(item: $clearMode) { m in
            if let d = doc {
                VetisClearSheet(doc: d, mode: m.mode, store: store) { r in finish(r) }
            }
        }
        .sheet(item: $receiptTarget) { t in
            VetisReceiptSheet(target: t, store: store) { r in finish(r) }
        }
        .sheet(item: $link) { l in
            SafariView(url: l.url).ignoresSafeArea()
        }
    }

    // ── Секции ───────────────────────────────────────────────────────────────

    private func headSection(_ d: VetisDoc) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Text(d.productName ?? "Продукция")
                    .font(.headline)
                    .foregroundColor(Brand.text)
                Text(VetisLogic.volumeLine(d))
                    .font(.title3.weight(.semibold))
                    .foregroundColor(Brand.text)
                TimelineView(.periodic(from: Date(), by: 30)) { ctx in
                    chips(d, now: ctx.date.addingTimeInterval(store.skew))
                }
            }
            .padding(.vertical, 4)
            .accessibilityElement(children: .combine)
            if d.transshipment {
                Text("Была перегрузка транспорта: нужны номера новых ТС. Такой ВСД гасится в Меркурий.ХС.")
                    .font(.footnote).foregroundColor(Brand.amber)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let e = d.lastError, !e.isEmpty {
                Text(e).font(.footnote).foregroundColor(Brand.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .listRowBackground(Brand.card)
    }

    @ViewBuilder
    private func chips(_ d: VetisDoc, now: Date) -> some View {
        let state = VetisLogic.stateChip(d)
        let dl = (d.canClear || d.isSending) ? VetisLogic.deadline(d.deadlineAt, now: now) : nil
        if state != nil || dl != nil {
            WrapHStack(spacing: 6) {
                if let s = state { StatusBadge(text: s.text, color: s.tone.color) }
                if let x = dl { StatusBadge(text: x.text, color: x.tone.color) }
            }
        }
    }

    private func infoSection(_ d: VetisDoc) -> some View {
        Section("Документ") {
            Group {
                InfoRow(label: "Статус", value: VetisLogic.docStatus(d.status))
                InfoRow(label: "Поставщик", value: supplierText(d))
                InfoRow(label: "ТТН", value: VetisLogic.ttnTitle(d.ttn))
                if let v = d.vehicleNumber, !v.isEmpty { InfoRow(label: "Транспорт", value: v) }
                if !VetisLogic.day(d.prodDate).isEmpty { InfoRow(label: "Произведено", value: VetisLogic.day(d.prodDate)) }
                if !VetisLogic.day(d.expDate).isEmpty { InfoRow(label: "Годен до", value: VetisLogic.day(d.expDate)) }
                if let b = d.batchId, !b.isEmpty { InfoRow(label: "Партия", value: b) }
            }
            infoMore(d)
        }
        .listRowBackground(Brand.card)
    }

    @ViewBuilder
    private func infoMore(_ d: VetisDoc) -> some View {
        Group {
            if let c = d.confirmedAt, !c.isEmpty { InfoRow(label: "ВСД оформлен", value: DateFmt.short(c)) }
            if let dl = d.deadlineAt, !dl.isEmpty { InfoRow(label: "Срок гашения", value: DateFmt.short(dl)) }
            if d.acceptedVolume != nil {
                InfoRow(label: "Принято / возвращено",
                        value: "\(VetisLogic.vol(d.acceptedVolume)) / \(VetisLogic.vol(d.returnedVolume))")
            }
            if let at = d.clearedAt, !at.isEmpty {
                let who = (d.clearedBy ?? "").isEmpty ? "" : ", \(d.clearedBy ?? "")"
                InfoRow(label: "Погашен", value: "\(DateFmt.short(at))\(who)")
            }
            if let a = d.autoAt, !a.isEmpty, d.canClear, d.opState == "none" {
                InfoRow(label: "Автогашение", value: DateFmt.short(a))
            }
            InfoRow(label: "Сопоставлено с", value: mappingText(d))
        }
        Group {
            if let u = d.uuid, !u.isEmpty { copyRow("UUID ВСД", u) }
            if let r = d.returnVsdUuid, !r.isEmpty { copyRow("Возвратный ВСД", r) }
        }
    }

    private func copyRow(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.subheadline).foregroundColor(Brand.muted)
            Text(value)
                .font(.system(.footnote, design: .monospaced))
                .foregroundColor(Brand.text)
                .textSelection(.enabled)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func actionsSection(_ d: VetisDoc) -> some View {
        if d.canClear {
            Section {
                Button { askAccept = true } label: {
                    Label("Принять полностью", systemImage: "checkmark.seal")
                }
                Button { clearMode = VetisClearMode(mode: "partial") } label: {
                    Label("Принять частично", systemImage: "scalemass")
                }
                Button(role: .destructive) { clearMode = VetisClearMode(mode: "return_all") } label: {
                    Label("Вернуть поставщику", systemImage: "arrow.uturn.backward")
                }
                if store.busy { HStack { Spacer(); ProgressView(); Spacer() } }
            } header: {
                Text("Гашение")
            } footer: {
                Text("Погасить ВСД нужно в течение 24 часов после доставки. При недовесе, порче или отказе — сразу, с возвратным ВСД и актом несоответствия.")
            }
            .disabled(store.busy)
            .listRowBackground(Brand.card)
        } else if d.isSending {
            Section {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Отправляется в ВетИС — статус обновится сам.")
                        .font(.footnote).foregroundColor(Brand.text)
                }
            }
            .listRowBackground(Brand.card)
        }
    }

    @ViewBuilder
    private func receiptSection(_ d: VetisDoc) -> some View {
        if let rid = d.receiptDocId {
            Section("Приход на склад") {
                if Session.shared.can("documents") {
                    NavigationLink { DocumentDetailView(docId: rid) } label: {
                        Label("Документ прихода № \(rid)", systemImage: "doc.text")
                    }
                } else {
                    InfoRow(label: "Документ прихода", value: "№ \(rid)")
                }
            }
            .listRowBackground(Brand.card)
        } else if VetisLogic.receiptAllowed(d) {
            Section {
                Button { receiptTarget = VetisReceiptTarget(docIds: [d.id]) } label: {
                    Label("Создать приход на склад", systemImage: "shippingbox")
                }
                .disabled(store.busy)
            } header: {
                Text("Приход на склад")
            } footer: {
                Text(d.mapped
                     ? "Черновик документа: количество — фактически принятое, цены укажите в документе."
                     : "Позиция не сопоставлена с товаром — сопоставьте её в кабинете или пропустите при создании прихода.")
            }
            .listRowBackground(Brand.card)
        }
    }

    private func opsSection(_ d: VetisDoc) -> some View {
        Section("Операции с ВетИС") {
            ForEach(d.ops) { o in
                VStack(alignment: .leading, spacing: 3) {
                    let st = VetisLogic.opStatus(o.status)
                    HStack {
                        Text(VetisLogic.opKind(o.kind)).font(.subheadline).foregroundColor(Brand.text)
                        Spacer()
                        StatusBadge(text: st.text, color: st.tone.color)
                    }
                    Text(opMeta(o)).font(.caption).foregroundColor(Brand.muted)
                    if let e = o.errorText, !e.isEmpty {
                        Text(e).font(.caption).foregroundColor(Brand.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
        .listRowBackground(Brand.card)
    }

    // ── Тексты ───────────────────────────────────────────────────────────────

    private func supplierText(_ d: VetisDoc) -> String {
        let name = d.supplier?.name ?? "—"
        if let site = d.supplier?.site, !site.isEmpty, site != name { return "\(name)\n\(site)" }
        return name
    }

    private func mappingText(_ d: VetisDoc) -> String {
        guard let m = d.mapping, let name = m.targetName, !name.isEmpty else {
            return d.mapped ? "да" : "нет — сопоставьте в кабинете"
        }
        if let f = m.factor, f != 1 { return "\(name) (×\(VetisLogic.vol(f)))" }
        return name
    }

    private func opMeta(_ o: VetisOp) -> String {
        var parts: [String] = []
        if let c = o.createdAt, !c.isEmpty { parts.append(DateFmt.short(c)) }
        if o.source == "auto" { parts.append("автогашение") }
        else if let u = o.userName, !u.isEmpty { parts.append(u) }
        return parts.joined(separator: " · ")
    }

    private var acceptMessage: String {
        guard let d = doc else { return "" }
        let name = d.productName ?? "Продукция"
        let vol = VetisLogic.volUnit(d.volume, d.unit)
        let sup = d.supplier?.name ?? "поставщика"
        return "\(name) — \(vol) от «\(sup)». Перед гашением мы перепроверим статус ВСД в Меркурии. Отменить гашение нельзя."
    }

    // ── Загрузка и действия ──────────────────────────────────────────────────

    private func load(silent: Bool = false) async {
        let wasSending = doc?.isSending == true
        do {
            let d = try await API.shared.vetisDoc(id: docId)
            doc = d
            loadError = nil
            // Ответ ВетИС пришёл — список под карточкой тоже перечитать.
            if wasSending && !d.isSending { await store.loadDocs(silent: true) }
        } catch is CancellationError {
        } catch {
            if !silent || doc == nil { loadError = VetisLogic.errorText(error) }
        }
    }

    private func pollWhileSending() async {
        guard doc?.isSending == true else { return }
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if Task.isCancelled { break }
            await load(silent: true)
        }
    }

    private func reload() {
        loadError = nil
        Task { @MainActor in await load() }
    }

    private func acceptAll() {
        guard let d = doc else { return }
        let s = store
        Task { @MainActor in
            let r = await s.acceptAll([d])
            finish(r)
        }
    }

    /// Итог действия: успех и «могло выполниться» — сообщением в карточке, отказ — окном. Карточку — перечитать.
    private func finish(_ r: VetisActionResult) {
        switch r {
        case .ok(let t):
            notice = VetisNote(id: UUID().uuidString, tone: .ok, text: t)
            UIAccessibility.post(notification: .announcement, argument: t)
        case .ambiguous(let t):
            notice = VetisNote(id: UUID().uuidString, tone: .warn, text: t)
            UIAccessibility.post(notification: .announcement, argument: t)
        case .failed(let t):
            error = t
        }
        Task { @MainActor in await load(silent: true) }
    }

    private func openCabinet() {
        if let u = VetisLogic.cabinetURL { link = PayLink(url: u) }
    }
}

// ── Лист «Принять частично» / «Вернуть поставщику» ───────────────────────────

struct VetisClearSheet: View {
    let doc: VetisDoc
    /// partial | return_all
    let mode: String
    @ObservedObject var store: VetisStore
    /// Окончательный итог (успех или «могло выполниться») — лист закрывается.
    let onDone: (VetisActionResult) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var acceptedText = ""
    @State private var reason = ""
    @State private var note = ""
    @State private var setDelivery = false
    @State private var deliveryAt = Date()
    @State private var notified = false
    @State private var error: String?
    @State private var askConfirm = false

    private var isPartial: Bool { mode == "partial" }
    private var unitText: String {
        let u = (doc.unit ?? "").trimmingCharacters(in: .whitespaces)
        return u.isEmpty ? "ед." : u
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(doc.productName ?? "Продукция").font(.headline).foregroundColor(Brand.text)
                        Text("В ВСД: \(VetisLogic.volUnit(doc.volume, doc.unit)) · \(doc.supplier?.name ?? "поставщик")")
                            .font(.subheadline).foregroundColor(Brand.muted)
                    }
                    .accessibilityElement(children: .combine)
                }
                .listRowBackground(Brand.card)

                if isPartial {
                    Section {
                        TextField("Фактически принято, \(unitText)", text: $acceptedText)
                            .keyboardType(.decimalPad)
                            .accessibilityLabel("Фактически принято, \(unitText)")
                    } header: {
                        Text("Фактически принято")
                    } footer: {
                        Text(VetisLogic.returnHint(acceptedText, volume: doc.volume, unit: doc.unit)
                             ?? "Меньше, чем в ВСД. Остаток вернётся поставщику возвратным ВСД.")
                    }
                    .listRowBackground(Brand.card)
                } else {
                    Section {
                        Text("Вся партия (\(VetisLogic.volUnit(doc.volume, doc.unit))) будет возвращена поставщику возвратным ВСД.")
                            .font(.subheadline).foregroundColor(Brand.text)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .listRowBackground(Brand.card)
                }

                Section {
                    Picker("Причина", selection: $reason) {
                        ForEach(VetisLogic.reasons) { r in
                            Text(r.title).tag(r.code)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                    TextField("Пояснение (необязательно)", text: $note, axis: .vertical)
                        .lineLimit(2...5)
                } header: {
                    Text("Причина (попадёт в акт несоответствия)")
                }
                .listRowBackground(Brand.card)

                Section {
                    Toggle("Указать время доставки", isOn: $setDelivery)
                    if setDelivery {
                        DatePicker("Доставлено", selection: $deliveryAt, in: deliveryRange,
                                   displayedComponents: [.date, .hourAndMinute])
                    }
                } footer: {
                    Text("Если не указать — время отправки.")
                }
                .listRowBackground(Brand.card)

                Section {
                    Toggle("Я уведомил поставщика о расхождении (п. 24 приказа Минсельхоза № 862 — до гашения)", isOn: $notified)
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
                    Button { validate() } label: {
                        HStack {
                            Spacer()
                            if store.busy { ProgressView() }
                            Text(submitTitle).font(.body.weight(.semibold))
                            Spacer()
                        }
                    }
                    .disabled(store.busy)
                }
                .listRowBackground(Brand.card)
            }
            .scrollContentBackground(.hidden)
            .background(Brand.bg.ignoresSafeArea())
            .navigationTitle(sheetTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { dismiss() }.disabled(store.busy)
                }
            }
            .interactiveDismissDisabled(store.busy)
            .confirmationDialog(confirmTitle, isPresented: $askConfirm, titleVisibility: .visible) {
                Button(submitTitle, role: .destructive) { submit() }
                Button("Отмена", role: .cancel) {}
            } message: {
                Text(confirmText)
            }
            .onAppear {
                if reason.isEmpty { reason = isPartial ? "volume" : "refuse" }
            }
        }
    }

    private var sheetTitle: String { isPartial ? "Принять частично" : "Вернуть поставщику" }
    private var submitTitle: String { isPartial ? "Принять и вернуть остаток" : "Вернуть всё" }
    private var confirmTitle: String { isPartial ? "Принять частично?" : "Вернуть всю партию?" }

    private var deliveryRange: ClosedRange<Date> {
        let now = Date()
        return now.addingTimeInterval(-29 * 86400)...now
    }

    private var confirmText: String {
        if isPartial, let a = VetisLogic.parseVolume(acceptedText) {
            return "Принято \(VetisLogic.volUnit(a, doc.unit)), остальное вернётся поставщику. Гашение в Меркурии нельзя отменить."
        }
        return "Партия вернётся поставщику возвратным ВСД. Гашение в Меркурии нельзя отменить."
    }

    private func validate() {
        error = nil
        if isPartial, let e = VetisLogic.partialError(acceptedText, volume: doc.volume) {
            error = e
            return
        }
        guard notified else {
            error = "Подтвердите, что поставщик уведомлён."
            return
        }
        askConfirm = true
    }

    private func submit() {
        var req = VetisClearRequest(mode: mode, docIds: [doc.id])
        if isPartial { req.accepted = [doc.id: VetisLogic.volumeOut(acceptedText)] }
        req.reasonCode = reason.isEmpty ? (isPartial ? "volume" : "refuse") : reason
        req.description = note
        req.supplierNotified = notified
        if setDelivery { req.deliveryAt = min(deliveryAt, Date()) }
        let okWord = isPartial ? "Принято частично" : "Возвращено"
        let s = store
        let done = onDone
        Task { @MainActor in
            let r = await s.clear(req, okWord: okWord)
            switch r {
            case .failed(let t):
                error = t   // лист остаётся: поправить и отправить ещё раз
            default:
                done(r)
                dismiss()
            }
        }
    }
}

// ── Лист «Приход на склад» ───────────────────────────────────────────────────

struct VetisReceiptSheet: View {
    let target: VetisReceiptTarget
    @ObservedObject var store: VetisStore
    let onDone: (VetisActionResult) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var skipUnmapped = false
    @State private var error: String?
    @State private var link: PayLink?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("Создадим черновик документа прихода по \(target.docIds.count) ВСД: позиции — по сопоставлению с товарами, количество — фактически принятое (с учётом коэффициента), в комментарий — ТТН и номера ВСД. Цен в ВСД нет — укажите их в документе и проведите.")
                        .font(.subheadline).foregroundColor(Brand.text)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .listRowBackground(Brand.card)
                Section {
                    Toggle("Пропустить несопоставленные позиции (иначе сначала сопоставьте их в кабинете)", isOn: $skipUnmapped)
                }
                .listRowBackground(Brand.card)
                if let e = error {
                    Section {
                        Text(e).font(.footnote).foregroundColor(Brand.red)
                            .fixedSize(horizontal: false, vertical: true)
                        if e.contains("сопоставьте") {
                            Button { openCabinet() } label: {
                                Label("Открыть в кабинете", systemImage: "safari")
                            }
                            .accessibilityHint(VetisLogic.cabinetHint)
                        }
                    }
                    .listRowBackground(Brand.card)
                }
                Section {
                    Button { submit() } label: {
                        HStack {
                            Spacer()
                            if store.busy { ProgressView() }
                            Text("Создать приход").font(.body.weight(.semibold))
                            Spacer()
                        }
                    }
                    .disabled(store.busy)
                }
                .listRowBackground(Brand.card)
            }
            .scrollContentBackground(.hidden)
            .background(Brand.bg.ignoresSafeArea())
            .navigationTitle("Приход на склад из ВСД")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { dismiss() }.disabled(store.busy)
                }
            }
            .interactiveDismissDisabled(store.busy)
            .sheet(item: $link) { l in
                SafariView(url: l.url).ignoresSafeArea()
            }
        }
    }

    private func submit() {
        error = nil
        let s = store
        let ids = target.docIds
        let skip = skipUnmapped
        let done = onDone
        Task { @MainActor in
            let r = await s.receipt(ids: ids, skipUnmapped: skip)
            switch r {
            case .failed(let t):
                error = t
            default:
                done(r)
                dismiss()
            }
        }
    }

    private func openCabinet() {
        if let u = VetisLogic.cabinetURL { link = PayLink(url: u) }
    }
}
