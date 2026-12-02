import SwiftUI

// ============================================================================
//  Круг Б (К-71, паритет с Android): «Посчитать» — пересчёт ЧЕРНОВИКА
//  инвентаризации (в т.ч. слепой «горячей ревизии» из кабинета).
//   «Сохранить»             — PUT /stock-documents/{id} {items:[…, counted]};
//   «Сохранить и провести»  — PUT, затем POST …/post (409 second_signer_required →
//                             лист «Подпись второго сотрудника»).
//  PUT заменяет ВСЕ строки — каждая уходит целиком, как пришла, с новым фактом.
//  counted:true — в строку ввели число (и 0), false — не трогали: сервер у слепой
//  считает «0 без counted» непосчитанным. Тексты — как на Android (kC_seller_texts.md).
// ============================================================================

struct DocCountRow: Identifiable {
    let id = UUID()
    let item: StockDocumentItem
    var factText: String
    var counted: Bool
}

@MainActor
final class DocCountModel: ObservableObject {
    let docId: Int
    @Published var doc: StockDocumentDetail?
    @Published var rows: [DocCountRow] = []
    @Published var state: LoadState = .idle
    @Published var busy = false
    @Published var error: String?
    /// Сохранено, но провести мешает подпись второго сотрудника — лист подписи.
    @Published var signerDocId: Int?

    init(docId: Int) { self.docId = docId }

    var blind: Bool { doc?.isBlindInventory == true }
    var planHidden: Bool { doc?.isPlanHidden == true }
    var notCounted: Int { rows.filter { !$0.counted }.count }

    func load() async {
        state = .loading
        do {
            let d = try await API.shared.document(id: docId)
            doc = d
            let isBlind = d.isBlindInventory
            rows = (d.items ?? []).map { (it: StockDocumentItem) -> DocCountRow in
                // Не слепая: все строки уже «с фактом». Слепая — как отдал сервер.
                let c: Bool = isBlind ? (it.counted == true) : (it.counted != false)
                return DocCountRow(item: it, factText: c ? DecimalInputField.format(it.qtyFact ?? 0) : "", counted: c)
            }
            // Ноль у посчитанной строки — «0», а не пусто (иначе выглядит непосчитанной).
            for i in rows.indices where rows[i].counted && rows[i].factText.isEmpty { rows[i].factText = "0" }
            state = .loaded
        } catch is CancellationError {
            state = .idle
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    func setText(_ id: UUID, _ text: String) {
        guard let i = rows.firstIndex(where: { $0.id == id }) else { return }
        rows[i].factText = text
        rows[i].counted = !text.trimmingCharacters(in: .whitespaces).isEmpty
    }

    func fact(_ r: DocCountRow) -> Decimal? {
        DecimalInputField.parse(r.factText)
    }

    /// Тело PUT: строки целиком. nil — есть нечитаемое число (текст ошибки в error).
    private func payload() -> [[String: Any]]? {
        var out: [[String: Any]] = []
        for r in rows {
            let it = r.item
            var f: Decimal = 0
            if r.counted {
                guard let v = fact(r) else {
                    error = "«\(it.name ?? "Позиция")»: факт — число, например 3 или 2,5"
                    return nil
                }
                f = v
            }
            var o: [String: Any] = [
                "name": it.name ?? "",
                "unit": it.unit ?? "",
                "qty": "\(f)",
                "qty_fact": "\(f)",
                // У слепой учётный остаток ставит сервер; у обычной — прежний план строки.
                "qty_plan": "\(it.qtyPlan ?? 0)",
                "price": "\(it.price ?? 0)",
                "counted": r.counted,
            ]
            if let p = it.productId, p > 0 { o["kind"] = "product"; o["id"] = p }
            else if let g = it.ingredientId, g > 0 { o["kind"] = "ingredient"; o["id"] = g }
            if let a = it.article, !a.isEmpty { o["article"] = a }
            if let b = it.barcode, !b.isEmpty { o["barcode"] = b }
            if let rs = it.reason, !rs.isEmpty { o["reason"] = rs }
            if let e = it.expiresAt?.prefix(10), e.count == 10, !e.hasPrefix("0000") { o["expires_at"] = String(e) }
            if let rp = it.retailPrice, rp > 0 { o["retail_price"] = "\(rp)" }
            out.append(o)
        }
        return out
    }

    /// nil — сохранено; иначе текст ошибки (он же в error).
    func save() async -> Bool {
        guard !busy else { return false }
        error = nil
        guard let items = payload() else { return false }
        busy = true; defer { busy = false }
        do {
            try await API.shared.saveDraftItems(docId: docId, items: items)
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    /// Сохранить и провести. true — проведён; false — ошибка или ждём подпись (signerDocId).
    func saveAndPost() async -> Bool {
        guard await save() else { return false }
        busy = true; defer { busy = false }
        do {
            _ = try await API.shared.postDocumentDetailed(id: docId)
            return true
        } catch let e as APIDetailedError where e.needsSecondSigner {
            signerDocId = docId
            return false
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    func postSigned(confirm: [String: Any]) async -> String? {
        do {
            _ = try await API.shared.postDocumentSigned(id: docId, confirm: confirm)
            return nil
        } catch {
            return API.signerFailText(error)
        }
    }
}

struct DocCountSheet: View {
    /// Итог для списка: «Пересчёт сохранён» / «Документ проведён»; nil — закрыли без изменений.
    let onDone: (String?) -> Void
    @StateObject private var vm: DocCountModel
    @Environment(\.dismiss) private var dismiss
    @State private var changed = false
    /// Не слепая: непосчитанные строки проведутся фактом 0 (сервер counted у неё не смотрит) — переспрос.
    @State private var confirmZeroPost = false
    @State private var confirmLeave = false

    init(docId: Int, onDone: @escaping (String?) -> Void) {
        self.onDone = onDone
        _vm = StateObject(wrappedValue: DocCountModel(docId: docId))
    }

    /// «N строк не посчитаны — провести с фактом 0?»
    private var zeroPostTitle: String {
        let n = vm.notCounted
        return "\(n) \(ImpLogic.plural(n, "строка не посчитана", "строки не посчитаны", "строк не посчитаны")) — провести с фактом 0?"
    }

    private var canPost: Bool {
        Session.shared.can("documents.post") && !vm.rows.isEmpty && (!vm.blind || vm.notCounted == 0)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("Введите факт по каждой строке. Позиции нет — введите 0.")
                        .font(.callout).foregroundColor(Brand.text)
                    if vm.planHidden {
                        Text("Слепая инвентаризация: учётный остаток скрыт").font(.caption).foregroundColor(Brand.muted)
                    } else if vm.blind {
                        Text("Слепая инвентаризация").font(.caption).foregroundColor(Brand.muted)
                    }
                }
                .listRowBackground(Brand.card)
                Section {
                    ForEach(vm.rows) { r in
                        row(r)
                    }
                }
                .listRowBackground(Brand.card)
                Section {
                    if vm.notCounted > 0 {
                        Text("Не посчитано позиций: \(vm.notCounted)").font(.footnote).foregroundColor(Brand.amber)
                    }
                    if let e = vm.error {
                        Text(e).font(.footnote).foregroundColor(Brand.red)
                    }
                    Button { Task { await saveOnly() } } label: {
                        HStack { Spacer(); if vm.busy { ProgressView() } else { Text("Сохранить").bold() }; Spacer() }
                    }
                    .disabled(vm.busy || vm.rows.isEmpty)
                    if Session.shared.can("documents.post") {
                        Button {
                            if !vm.blind && vm.notCounted > 0 { confirmZeroPost = true }
                            else { Task { await saveAndPost() } }
                        } label: {
                            HStack { Spacer(); Text("Сохранить и провести"); Spacer() }
                        }
                        .disabled(vm.busy || !canPost)
                        .alert(zeroPostTitle,
                               isPresented: $confirmZeroPost) {
                            Button("Провести с фактом 0", role: .destructive) { Task { await saveAndPost() } }
                            Button("Отмена", role: .cancel) {}
                        } message: {
                            Text("Остаток этих позиций станет 0. Чтобы не обнулять — введите факт в каждой строке.")
                        }
                    }
                }
                .listRowBackground(Brand.card)
            }
            .scrollContentBackground(.hidden)
            .background(Brand.bg.ignoresSafeArea())
            .navigationTitle("Пересчёт: \(vm.doc?.number ?? "")")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Закрыть") {
                        if changed { confirmLeave = true } else { dismiss() }
                    }
                    .disabled(vm.busy)
                }
            }
            .interactiveDismissDisabled(vm.busy || changed)
            .listState(vm.state, isEmpty: vm.rows.isEmpty,
                       emptyIcon: "list.clipboard", emptyTitle: "В документе нет строк",
                       retry: { Task { await vm.load() } })
            .task { if vm.state != .loaded { await vm.load() } }
            .alert("Выйти без сохранения?", isPresented: $confirmLeave) {
                Button("Выйти", role: .destructive) { dismiss() }
                Button("Остаться", role: .cancel) {}
            } message: {
                Text("Введённые факты не сохранены.")
            }
            .sheet(item: signerBinding) { t in
                DocSignerSheet(docId: t.docId,
                               submit: { conf in await vm.postSigned(confirm: conf) },
                               onSigned: { finish("Документ проведён") })
            }
        }
    }

    private var signerBinding: Binding<DocSignerTarget?> {
        Binding(
            get: { vm.signerDocId.map { DocSignerTarget(docId: $0) } },
            set: { if $0 == nil { vm.signerDocId = nil } }
        )
    }

    private func row(_ r: DocCountRow) -> some View {
        let f = vm.fact(r)
        return VStack(alignment: .leading, spacing: 4) {
            Text(r.item.name ?? "—").font(.subheadline).foregroundColor(Brand.text)
            HStack(spacing: 8) {
                TextField("Факт", text: Binding(
                    get: { r.factText },
                    set: { changed = true; vm.setText(r.id, $0) }
                ))
                .keyboardType(.decimalPad)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 140)
                .accessibilityLabel("Факт: \(r.item.name ?? "позиция")")
                Text(r.item.unit ?? "").font(.caption).foregroundColor(Brand.muted)
                Spacer()
            }
            if !r.counted {
                Text("не посчитано").font(.caption2).foregroundColor(Brand.amber)
            } else if !vm.planHidden, let plan = r.item.qtyPlan {
                let diff = (f ?? 0) - plan
                Text("По учёту \(QtyFmt.qty(plan)) · разница \(diff > 0 ? "+" : "")\(QtyFmt.qty(diff))")
                    .font(.caption2).foregroundColor(diff == 0 ? Brand.muted : Brand.red)
            }
        }
        .padding(.vertical, 2)
    }

    private func saveOnly() async {
        if await vm.save() { changed = false; finish("Пересчёт сохранён") }
    }

    private func saveAndPost() async {
        if await vm.saveAndPost() { finish("Документ проведён") }
        else if vm.signerDocId != nil { changed = false }   // пересчёт уже сохранён
    }

    private func finish(_ text: String) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            onDone(text)
            dismiss()
        }
    }
}
