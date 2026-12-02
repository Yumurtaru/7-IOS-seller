import SwiftUI
import UIKit

// ============================================================================
//  Круг В, п. 8: «Честный ЗНАК» → «Кеги и краны» (GET/POST/PUT/DELETE marking/taps,
//  POST marking/kegs/{id}/finish, POST marking/documents kind=tap).
//  «Кега закончилась» — у крана, с телефона. «Поставить кегу» создаёт черновик
//  «Подключение кеги к крану»; подписать его УКЭП можно только в кабинете на
//  компьютере (не позднее следующего рабочего дня).
// ============================================================================

struct MarkingKegsTab: View {
    @ObservedObject var vm: MarkingModel
    let openCabinet: (String) -> Void
    @State private var finishing: MarkingKeg?
    @State private var removing: MarkingTap?
    @State private var renaming: MarkingTap?
    @State private var renameText = ""
    @State private var adding = false
    @State private var addText = ""
    @State private var putKeg: MarkingPutKegTarget?

    var body: some View {
        listView
        .alert("Кега закончилась?", isPresented: Binding(
            get: { finishing != nil },
            set: { if !$0 { finishing = nil } }
        ), presenting: finishing) { k in
            Button("Отмена", role: .cancel) { finishing = nil }
            Button("Да, закончилась") { finish(k) }
        } message: { _ in
            Text("Снимем её с крана. Подключение в Честном ЗНАКе отменять не нужно.")
        }
        .alert("Убрать кран?", isPresented: Binding(
            get: { removing != nil },
            set: { if !$0 { removing = nil } }
        ), presenting: removing) { t in
            Button("Отмена", role: .cancel) { removing = nil }
            Button("Убрать", role: .destructive) { remove(t) }
        } message: { _ in
            Text("Кран исчезнет из списка. История кег сохранится.")
        }
        .alert("Переименовать кран", isPresented: Binding(
            get: { renaming != nil },
            set: { if !$0 { renaming = nil } }
        ), presenting: renaming) { t in
            TextField("Название", text: $renameText)
            Button("Отмена", role: .cancel) { renaming = nil }
            Button("Сохранить") { rename(t) }
        }
        .alert("Новый кран", isPresented: $adding) {
            TextField("Название крана", text: $addText)
            Button("Отмена", role: .cancel) { addText = "" }
            Button("Добавить") { add() }
        } message: {
            Text("Например, «Кран 1» или «Светлое»")
        }
        .sheet(item: $putKeg, onDismiss: afterPutKeg) { target in
            MarkingPutKegSheet(taps: vm.taps?.taps ?? [], tapId: target.tapId, canSign: vm.canSign)
        }
    }

    private var listView: some View {
        List {
            MarkingStatusSection(vm: vm, openCabinet: openCabinet)
            headSection
            if vm.taps == nil {
                loadSection
            }
            if let t = vm.taps {
                if t.taps.isEmpty && t.unassigned.isEmpty {
                    Section {
                        EmptyState(icon: "drop", title: "Кранов пока нет",
                                   subtitle: "Добавьте краны — и фиксируйте, какая кега на каком кране стоит.")
                    }
                    .listRowBackground(Brand.card)
                }
                ForEach(t.taps) { tap in
                    tapSection(tap)
                }
                if !t.unassigned.isEmpty {
                    Section("Кеги без крана") {
                        ForEach(t.unassigned) { k in kegRow(k) }
                    }
                    .listRowBackground(Brand.card)
                }
                if !t.history.isEmpty {
                    historySection(t.history)
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .refreshable {
            await vm.loadTaps()
            await vm.loadState()
        }
        .task { if vm.taps == nil { await vm.loadTaps() } }
    }

    /// Первая загрузка кранов: крутилка или ошибка с «Повторить» (строкой списка, а не поверх шапки).
    private var loadSection: some View {
        Section {
            if case .failed(let msg) = vm.tapsState {
                ErrorBanner(message: msg, retry: { Task { await vm.loadTaps() } })
            } else {
                HStack {
                    Spacer()
                    ProgressView()
                    Spacer()
                }
                .padding(.vertical, 12)
            }
        }
        .listRowBackground(Brand.card)
    }

    private var headSection: some View {
        Section {
            if case .failed(let msg) = vm.tapsState, vm.taps != nil {
                Text("Не обновилось: \(msg)")
                    .font(.footnote.weight(.semibold))
                    .foregroundColor(Brand.red)
            }
            if let n = vm.notice {
                Label(n, systemImage: "checkmark.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(Brand.green)
            }
            Text("Поставили кегу на кран — подтвердите это в Честном ЗНАКе не позднее следующего рабочего дня. Пролив и пену ЧЗ не принимает — продажи пива идут чеками кассы.")
                .font(.footnote)
                .foregroundColor(Brand.muted)
            HStack(spacing: 12) {
                Button {
                    addText = ""
                    adding = true
                } label: {
                    Label("Добавить кран", systemImage: "plus")
                }
                .buttonStyle(.bordered)
                Button {
                    putKeg = MarkingPutKegTarget(tapId: nil)
                } label: {
                    Label("Поставить кегу", systemImage: "barcode.viewfinder")
                }
                .buttonStyle(.borderedProminent)
                .tint(Brand.accent)
                Spacer(minLength: 0)
            }
            .disabled(vm.busy)
        }
        .listRowBackground(Brand.card)
    }

    private func tapSection(_ tap: MarkingTap) -> some View {
        Section {
            HStack {
                Text(tap.title)
                    .font(.headline)
                    .foregroundColor(Brand.text)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Menu {
                    Button {
                        renameText = tap.name ?? ""
                        renaming = tap
                    } label: {
                        Label("Переименовать", systemImage: "pencil")
                    }
                    Button(role: .destructive) {
                        removing = tap
                    } label: {
                        Label("Убрать", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.title3)
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("Действия с краном \(tap.title)")
                .disabled(vm.busy)
            }
            if tap.kegs.isEmpty {
                HStack {
                    Text("Свободен.").font(.subheadline).foregroundColor(Brand.muted)
                    Spacer()
                    Button("Поставить кегу") {
                        putKeg = MarkingPutKegTarget(tapId: tap.id)
                    }
                    .buttonStyle(.bordered)
                    .disabled(vm.busy)
                }
            } else {
                ForEach(tap.kegs) { k in kegRow(k) }
            }
        }
        .listRowBackground(Brand.card)
    }

    private func kegRow(_ k: MarkingKeg) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(k.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(Brand.text)
                Text(k.tail)
                    .font(.caption.monospaced())
                    .foregroundColor(Brand.muted)
            }
            if k.isConnected {
                StatusBadge(text: "Подтверждена в ЧЗ", color: Brand.green)
            } else {
                StatusBadge(text: (k.docStatusLabel ?? "").isEmpty ? "Ждёт подтверждения" : (k.docStatusLabel ?? ""),
                            color: Brand.amber)
            }
            if let v = MarkingLogic.kegVolumeLine(sold: k.soldL, left: k.leftL, volume: k.volumeL) {
                Text(v)
                    .font(.caption.weight(MarkingLogic.kegEmpty(left: k.leftL, volume: k.volumeL) ? .semibold : .regular))
                    .foregroundColor(MarkingLogic.kegEmpty(left: k.leftL, volume: k.volumeL) ? Brand.red : Brand.muted)
            }
            Text(kegDates(k))
                .font(.caption)
                .foregroundColor(expiryColor(k))
            if k.isPlanned, let by = k.confirmBy, !by.isEmpty {
                Text(confirmLine(by, k.confirmState))
                    .font(.caption.weight(.semibold))
                    .foregroundColor(k.confirmState == "overdue" ? Brand.red : Brand.amber)
            }
            if let e = k.docError, !e.isEmpty {
                Text(e).font(.caption).foregroundColor(Brand.red)
            }
            kegActions(k)
        }
        .padding(.vertical, 3)
    }

    @ViewBuilder
    private func kegActions(_ k: MarkingKeg) -> some View {
        if k.isConnected {
            Button("Закончилась") { finishing = k }
                .buttonStyle(.bordered)
                .tint(Brand.accent)
                .disabled(vm.busy)
                .accessibilityHint("Снять кегу с крана")
        } else if k.isPlanned && k.docStatus == "draft" {
            if vm.canSign {
                Button("Подписать в кабинете") { openCabinet("docs") }
                    .buttonStyle(.bordered)
                    .tint(Brand.accent)
                    .accessibilityHint("Документ подключения подписывают электронной подписью в кабинете")
            } else {
                Text("Подписать может владелец или сотрудник с правом «Проведение документов»")
                    .font(.caption)
                    .foregroundColor(Brand.muted)
            }
        }
    }

    /// «На кране с дд.мм.гггг · годна до дд.мм.гггг (ещё N дн.)» / «срок после вскрытия не указан».
    private func kegDates(_ k: MarkingKeg) -> String {
        let since = "На кране с \(MarkingLogic.dmy(k.connectDate))"
        guard let exp = k.expiresOn, !exp.isEmpty else { return "\(since) · срок после вскрытия не указан" }
        if let left = MarkingLogic.kegDaysLeft(k.daysLeft) {
            return "\(since) · годна до \(MarkingLogic.dmy(exp)) (\(left))"
        }
        return "\(since) · годна до \(MarkingLogic.dmy(exp))"
    }

    private func expiryColor(_ k: MarkingKeg) -> Color {
        guard k.expiresOn != nil, let d = k.daysLeft else { return Brand.muted }
        if d <= 1 { return Brand.red }
        if d <= 3 { return Brand.amber }
        return Brand.muted
    }

    private func confirmLine(_ by: String, _ state: String?) -> String {
        if let due = MarkingLogic.dueLabel(state) {
            return "Подтвердить до \(MarkingLogic.dmy(by)) (\(due))"
        }
        return "Подтвердить до \(MarkingLogic.dmy(by))"
    }

    private func historySection(_ rows: [MarkingKegHistory]) -> some View {
        Section {
            DisclosureGroup("История кег (\(rows.count))") {
                ForEach(rows) { h in
                    Text(historyLine(h))
                        .font(.caption)
                        .foregroundColor(Brand.muted)
                }
            }
        }
        .listRowBackground(Brand.card)
    }

    private func historyLine(_ h: MarkingKegHistory) -> String {
        var parts: [String] = []
        let name = (h.productName ?? "").isEmpty ? "Кега" : (h.productName ?? "")
        parts.append("\(name) …\(String((h.cis ?? "").suffix(8)))")
        if let t = h.tapName, !t.isEmpty { parts.append(t) }
        parts.append("с \(MarkingLogic.dmy(h.connectDate))")
        parts.append(h.state == "failed" ? "не подтверждена" : "снята")
        return parts.joined(separator: " · ")
    }

    // ── Действия ─────────────────────────────────────────────────────────────

    private func finish(_ k: MarkingKeg) {
        finishing = nil
        Task { @MainActor in await vm.finishKeg(k) }
    }

    private func remove(_ t: MarkingTap) {
        removing = nil
        Task { @MainActor in await vm.deleteTap(t) }
    }

    private func rename(_ t: MarkingTap) {
        let name = renameText
        renaming = nil
        Task { @MainActor in await vm.renameTap(t, to: name) }
    }

    private func add() {
        let name = addText
        addText = ""
        Task { @MainActor in await vm.addTap(name) }
    }

    private func afterPutKeg() {
        Task { @MainActor in
            await vm.loadTaps()
            await vm.loadState()
        }
    }
}

/// Цель листа «Поставить кегу»: кран заранее (из «Свободен») или выбрать в листе.
struct MarkingPutKegTarget: Identifiable {
    let id = UUID()
    let tapId: Int?
}

// ── Лист «Поставить кегу» ────────────────────────────────────────────────────

struct MarkingPutKegSheet: View {
    let taps: [MarkingTap]
    let canSign: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var tapId: Int
    @State private var code = ""
    @State private var connect = Date()
    @State private var withExp = false
    @State private var exp = Date().addingTimeInterval(86_400)
    @State private var busy = false
    @State private var errorText: String?
    @State private var result: MarkingDraftResponse?
    @State private var showScanner = false
    @State private var cabinet: PayLink?

    init(taps: [MarkingTap], tapId: Int?, canSign: Bool) {
        self.taps = taps
        self.canSign = canSign
        _tapId = State(initialValue: tapId ?? 0)
    }

    var body: some View {
        NavigationView {
            Form {
                Section {
                    Picker("Кран", selection: $tapId) {
                        Text("Без крана").tag(0)
                        ForEach(taps) { t in
                            Text(t.title).tag(t.id)
                        }
                    }
                }
                Section {
                    HStack {
                        TextField("Отсканируйте код кеги", text: $code)
                            .font(.callout.monospaced())
                            .autocorrectionDisabled(true)
                            .textInputAutocapitalization(.never)
                        Button {
                            showScanner = true
                        } label: {
                            Image(systemName: "barcode.viewfinder")
                                .font(.title3)
                                .frame(width: 44, height: 44)
                        }
                        .buttonStyle(.borderless)
                        .tint(Brand.accent)
                        .accessibilityLabel("Сканировать камерой")
                    }
                } header: {
                    Text("Код кеги (DataMatrix)")
                }
                Section {
                    DatePicker("Дата подключения", selection: $connect, in: ...Date(), displayedComponents: .date)
                    Toggle("Указать срок после вскрытия", isOn: $withExp)
                    if withExp {
                        DatePicker("Годна после вскрытия до", selection: $exp, in: minExp..., displayedComponents: .date)
                    }
                } footer: {
                    Text("Дату «годна до» можно не указывать — тогда ЧЗ посчитает срок по карточке товара. Подключение нужно подписать до следующего рабочего дня.")
                }
                if let e = errorText {
                    Section {
                        Text(e).font(.footnote).foregroundColor(Brand.red)
                    }
                }
                if let r = result {
                    resultSection(r)
                }
            }
            .disabled(busy)
            .navigationTitle("Поставить кегу на кран")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(result == nil ? "Отмена" : "Готово") { dismiss() }
                        .disabled(busy)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if busy {
                        ProgressView()
                    } else if result == nil {
                        Button("Создать документ") { submit() }
                            .disabled(code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
            .onChange(of: connect) { _ in
                if exp < minExp { exp = minExp }
            }
        }
        .interactiveDismissDisabled(busy)
        .fullScreenCover(isPresented: $showScanner) {
            BarcodeScannerScreen(onScan: scanned, markingMode: true)
        }
        .sheet(item: $cabinet) { l in
            SafariView(url: l.url).ignoresSafeArea()
        }
    }

    private var minExp: Date {
        Calendar.current.date(byAdding: .day, value: 1, to: connect) ?? connect
    }

    @ViewBuilder
    private func resultSection(_ r: MarkingDraftResponse) -> some View {
        Section {
            Label(resultTitle(r), systemImage: "checkmark.circle.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundColor(Brand.green)
            ForEach(Array(r.skipped.enumerated()), id: \.offset) { pair in
                Text("Пропущено: \(MarkingLogic.shortCis(pair.element.cis ?? "")) — \(pair.element.reason ?? "")")
                    .font(.caption)
                    .foregroundColor(Brand.amber)
            }
            Button("Открыть в кабинете") {
                if let u = API.markingCabinetURL(tab: "docs") { cabinet = PayLink(url: u) }
            }
            .accessibilityHint(PriceTagsLink.hint)
        }
    }

    /// «Документ № N создан — подпишите его в кабинете до дд.мм.гггг» / «Такой документ уже есть (№ N) — подпишите его в кабинете»;
    /// без права подписи — «… подписать его может владелец или сотрудник с правом «Проведение документов»».
    private func resultTitle(_ r: MarkingDraftResponse) -> String {
        let num = (r.doc?.docId).map { "№ \($0)" } ?? ""
        if !canSign {
            let head = r.existing == true ? "Такой документ уже есть (\(num))" : "Документ \(num) создан"
            return "\(head) — подписать его может владелец или сотрудник с правом «Проведение документов»"
        }
        if r.existing == true { return "Такой документ уже есть (\(num)) — подпишите его в кабинете" }
        if let due = r.doc?.dueDate, !due.isEmpty {
            return "Документ \(num) создан — подпишите его в кабинете до \(MarkingLogic.dmy(due))"
        }
        return "Документ \(num) создан — подпишите его в кабинете"
    }

    private func scanned(_ r: BarcodeScanResult) {
        code = r.value
    }

    private func submit() {
        let cis = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !busy, !cis.isEmpty else { return }
        // Сегодня — не шлём дату: сервер возьмёт «сегодня» по своим часам (иначе на востоке
        // после полуночи дата телефона опережает московскую и сервер ответит «в будущем»).
        let today = DateFmt.ymd(Date())
        let picked = DateFmt.ymd(connect)
        let connectDate: String? = picked == today ? nil : picked
        let expiration: String? = withExp ? DateFmt.ymd(exp) : nil
        let tap: Int? = tapId > 0 ? tapId : nil
        busy = true
        errorText = nil
        Task { @MainActor in
            defer { busy = false }
            do {
                let r = try await API.shared.markingPutKeg(tapId: tap, cis: cis, connectDate: connectDate, expiration: expiration)
                result = r
                UIAccessibility.post(notification: .announcement, argument: resultTitle(r))
            } catch {
                errorText = MarkingModel.outcomeUnknown(error)
                    ? "Связь прервалась — документ мог создаться. Повтор безопасен: второй документ по той же кеге не создастся."
                    : API.userText(error)
            }
        }
    }
}
