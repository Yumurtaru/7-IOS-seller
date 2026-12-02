import SwiftUI

// ============================================================================
//  Круг Б: остаток порций в стоп-листе (station_hall.php).
//   GET /api/seller/stop-list/portions          — счётчики магазина
//   PUT /api/seller/products/{id}/portions      {qty_left: 0…1 000 000 | null}
//  При 0 блюдо уходит в стоп; null («Без счётчика») — счёт снят.
//  Тексты — общие с Android (kC_seller_texts.md).
// ============================================================================

@MainActor
final class StopPortionsModel: ObservableObject {
    @Published var items: [StopPortion] = []
    @Published var loaded = false
    @Published var error: String?
    /// Итог правки (как на Android): «Остаток порций сохранён» / «Счётчик снят» / «Осталось 0 — блюдо в стоп-листе».
    @Published var notice: String?

    func load() async {
        do {
            items = try await API.shared.stopPortions()
            loaded = true
            error = nil
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// nil — сохранено; иначе текст ошибки для листа.
    func set(productId: Int, qty: Int?) async -> String? {
        do {
            _ = try await API.shared.setProductPortions(productId: productId, qtyLeft: qty)
            notice = qty == nil ? "Счётчик снят" : (qty == 0 ? "Осталось 0 — блюдо в стоп-листе" : "Остаток порций сохранён")
            await load()
            return nil
        } catch {
            return error.localizedDescription
        }
    }
}

/// Что правим: блюдо и текущий счётчик (nil — счётчика нет).
struct PortionEditTarget: Identifiable {
    let productId: Int
    let name: String
    let current: Int?
    var id: Int { productId }
}

/// Секция «Счётчики порций» в стоп-листе. Пусто — секции нет.
struct StopPortionsSection: View {
    @ObservedObject var model: StopPortionsModel
    let onEdit: (PortionEditTarget) -> Void

    var body: some View {
        if let n = model.notice {
            Section { Text(n).font(.footnote).foregroundColor(Brand.green) }
                .listRowBackground(Brand.card)
        }
        if let e = model.error, model.items.isEmpty {
            Section {
                Button { Task { await model.load() } } label: {
                    Text("Счётчики порций не загрузились: \(e) · Повторить")
                        .font(.footnote).foregroundColor(Brand.red)
                }
            }
            .listRowBackground(Brand.card)
        } else if !model.items.isEmpty {
            Section {
                ForEach(model.items) { p in
                    Button {
                        onEdit(PortionEditTarget(productId: p.id, name: p.name ?? "Блюдо", current: p.qtyLeft))
                    } label: {
                        HStack {
                            Text(p.name ?? "Блюдо").font(.subheadline).foregroundColor(Brand.text)
                            Spacer()
                            Text("осталось \(p.qtyLeft ?? 0)")
                                .font(.subheadline.weight(.semibold))
                                .foregroundColor((p.qtyLeft ?? 0) == 0 ? Brand.red : Brand.text)
                        }
                    }
                    .accessibilityHint("Изменить остаток порций")
                }
            } header: {
                Text("Счётчики порций")
            } footer: {
                Text("При 0 блюдо уходит в стоп-лист.")
            }
            .listRowBackground(Brand.card)
        }
    }
}

/// «Осталось порций…»: preset — блюдо уже выбрано (строка счётчика); nil — найти блюдо поиском.
struct PortionCounterSheet: View {
    @ObservedObject var stopVM: StopListViewModel
    @ObservedObject var model: StopPortionsModel
    let preset: PortionEditTarget?

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var picked: PortionEditTarget?
    @State private var qtyText = ""
    @State private var busy = false
    @State private var error: String?

    private var target: PortionEditTarget? { preset ?? picked }

    /// Целое 0…1 000 000, иначе nil.
    private var qty: Int? {
        let t = qtyText.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, t.allSatisfy({ $0.isASCII && $0.isNumber }), let v = Int(t), v >= 0, v <= 1_000_000 else { return nil }
        return v
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Блюдо") {
                    if let t = target {
                        HStack {
                            Text(t.name).foregroundColor(Brand.text)
                            Spacer()
                            if preset == nil {
                                Button("Другое") { picked = nil }.buttonStyle(.borderless)
                            }
                        }
                    } else {
                        TextField("Найти блюдо", text: $query)
                            .onChange(of: query) { stopVM.scheduleSearch($0) }
                        if let e = stopVM.searchError {
                            Text(e).font(.footnote).foregroundColor(Brand.red)
                        }
                        ForEach(stopVM.products.prefix(30)) { p in
                            Button {
                                let pid = p.id ?? 0
                                let cur = model.items.first(where: { $0.id == pid })?.qtyLeft
                                picked = PortionEditTarget(productId: pid, name: p.name ?? "Блюдо", current: cur)
                                qtyText = cur.map { String($0) } ?? ""
                            } label: {
                                Text(p.name ?? "—").foregroundColor(Brand.text)
                            }
                        }
                    }
                }
                .listRowBackground(Brand.card)
                if target != nil {
                    Section {
                        TextField("Осталось порций", text: Binding(
                            get: { qtyText },
                            set: { qtyText = String($0.filter { $0.isASCII && $0.isNumber }.prefix(7)) }
                        ))
                        .keyboardType(.numberPad)
                        .accessibilityLabel("Осталось порций")
                    } header: {
                        Text("Осталось порций")
                    } footer: {
                        Text("Целое число от 0 до 1 000 000. При 0 блюдо уходит в стоп-лист.")
                    }
                    .listRowBackground(Brand.card)
                    if let e = error {
                        Section { Text(e).font(.footnote).foregroundColor(Brand.red) }
                            .listRowBackground(Brand.card)
                    }
                    Section {
                        Button {
                            save(qty)
                        } label: {
                            HStack { Spacer(); if busy { ProgressView() } else { Text("Сохранить").bold() }; Spacer() }
                        }
                        .disabled(busy || qty == nil)
                        if target?.current != nil {
                            Button("Без счётчика") { save(nil) }
                                .frame(maxWidth: .infinity)
                                .disabled(busy)
                        }
                    }
                    .listRowBackground(Brand.card)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Brand.bg.ignoresSafeArea())
            .navigationTitle("Осталось порций")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() }.disabled(busy) }
            }
            .onAppear {
                if let p = preset { qtyText = p.current.map { String($0) } ?? "" }
            }
            .task { if preset == nil && stopVM.products.isEmpty { await stopVM.searchProducts("") } }
        }
    }

    private func save(_ value: Int?) {
        guard let t = target, !busy else { return }
        busy = true
        error = nil
        Task { @MainActor in
            let fail = await model.set(productId: t.productId, qty: value)
            busy = false
            if let fail { error = fail } else {
                await stopVM.load()   // 0 — блюдо встало в стоп; null/больше 0 — могло выйти из стопа
                dismiss()
            }
        }
    }
}
