import SwiftUI

// ============================================================================
//  А5460: «Изменить остаток» из карточки товара (как у Shopify / МоегоСклада:
//  «Задать новое / Прибавить / Убавить» + причина). Сначала предпросмотр (dry_run):
//  сервер пишет, что станет и где; затем «Применить» с ключом повтора окна —
//  обрыв связи не меняет остаток дважды. Паритет с Android (StockSetDialog.kt).
// ============================================================================

enum StockCardMode: String, CaseIterable, Identifiable {
    case set, add, sub
    var id: String { rawValue }
    var title: String {
        switch self {
        case .set: return "Задать"
        case .add: return "Прибавить"
        case .sub: return "Убавить"
        }
    }
}

@MainActor
final class StockCardModel: ObservableObject {
    @Published var mode: StockCardMode = .set { didSet { if mode != oldValue { edited() } } }
    @Published var qty = "" { didSet { if qty != oldValue { edited() } } }
    @Published var comment = "" { didSet { if comment != oldValue { edited() } } }
    @Published private(set) var preview: StockCardResult?
    @Published private(set) var error: String?
    @Published private(set) var busy = false

    let productId: Int
    /// Ключи этого окна: повтор «Применить» после обрыва уходит с тем же ключом.
    private let keys = IdempotencyKeys.form()

    init(productId: Int) { self.productId = productId }

    /// Любая правка — прежний предпросмотр уже не про это значение.
    private func edited() {
        preview = nil
        error = nil
    }

    /// Режим и количество для сервера; nil — не число (до 3 знаков) или ноль при «Прибавить/Убавить».
    private func request() -> (mode: String, qty: String)? {
        let t = qty.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: ",", with: ".")
        guard !t.isEmpty, let v = Money.strict(t, maxFraction: 3) else { return nil }
        if mode != .set && v == 0 { return nil }
        let s = "\(v)"
        switch mode {
        case .set: return (mode: "set", qty: s)
        case .add: return (mode: "delta", qty: s)
        case .sub: return (mode: "delta", qty: "-" + s)
        }
    }

    private var commentValue: String? {
        let c = comment.trimmingCharacters(in: .whitespacesAndNewlines)
        return c.isEmpty ? nil : String(c.prefix(200))
    }

    private static func text(_ error: Error) -> String {
        if API.isNoRoute(error) { return AnalyticsExtraText.unavailable }
        if let d = error as? APIDetailedError, let f = d.fields["qty"]?.first, !f.isEmpty { return f }
        return error.localizedDescription
    }

    /// Шаг 1: предпросмотр (ничего не меняет).
    func check() async {
        guard !busy else { return }
        guard let r = request() else {
            error = mode == .set ? "Количество — число, например 12 или 2,5"
                                 : "Укажите, на сколько изменить — число больше нуля"
            return
        }
        busy = true
        error = nil
        defer { busy = false }
        do {
            preview = try await API.shared.productStock(productId: productId, mode: r.mode, qty: r.qty,
                                                        comment: commentValue, dryRun: true, keys: nil)
        } catch is CancellationError {
        } catch {
            self.error = Self.text(error)
        }
    }

    /// Шаг 2: применить. Текст сервера — применено; nil — нет (причина в error).
    func apply() async -> String? {
        guard !busy, let r = request() else { return nil }
        busy = true
        error = nil
        defer { busy = false }
        do {
            let res = try await API.shared.productStock(productId: productId, mode: r.mode, qty: r.qty,
                                                        comment: commentValue, dryRun: false, keys: keys)
            let t = (res.message ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? "Остаток изменён" : t
        } catch is CancellationError {
            return nil
        } catch {
            if API.keyedOutcomeUnknown(error) {
                let raw = error.localizedDescription
                let msg = raw.hasSuffix(".") ? String(raw.dropLast()) : raw
                self.error = msg + ". Нажмите «Применить» ещё раз — остаток не изменится дважды"
            } else {
                self.error = Self.text(error)
            }
            return nil
        }
    }
}

struct StockCardSheet: View {
    @StateObject private var model: StockCardModel
    let unit: String
    let onDone: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    init(productId: Int, unit: String, onDone: @escaping (String) -> Void) {
        _model = StateObject(wrappedValue: StockCardModel(productId: productId))
        self.unit = unit
        self.onDone = onDone
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Как менять", selection: $model.mode) {
                        ForEach(StockCardMode.allCases) { m in
                            Text(m.title).tag(m)
                        }
                    }
                    .pickerStyle(.segmented)
                    HStack {
                        TextField(model.mode == .set ? "Новый остаток" : "Сколько", text: $model.qty)
                            .keyboardType(.decimalPad)
                        if !unit.isEmpty {
                            Text(verbatim: unit).foregroundColor(Brand.muted)
                        }
                    }
                    TextField("Причина (необязательно)", text: $model.comment)
                } footer: {
                    Text("Например: пересчёт, бой, приход без накладной. Причина попадёт в историю движения.")
                }
                if let p = model.preview {
                    Section {
                        Text(verbatim: previewLine(p))
                            .font(.headline)
                            .accessibilityLabel(previewA11y(p))
                        if let m = p.message, !m.isEmpty {
                            Text(verbatim: m).font(.footnote).foregroundColor(Brand.muted)
                        }
                    }
                }
                if let e = model.error {
                    Section { Text(verbatim: e).font(.footnote).foregroundColor(Brand.red) }
                }
                Section {
                    Button {
                        primary()
                    } label: {
                        HStack {
                            Spacer()
                            if model.busy {
                                ProgressView()
                            } else {
                                Text(primaryTitle).bold()
                            }
                            Spacer()
                        }
                    }
                    .disabled(model.busy || model.qty.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Brand.bg.ignoresSafeArea())
            .navigationTitle("Изменить остаток")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Отмена") { dismiss() }
                        .disabled(model.busy)
                }
            }
        }
        .interactiveDismissDisabled(model.busy)
    }

    private var unitSuffix: String { unit.isEmpty ? "" : " \(unit)" }

    private func previewLine(_ p: StockCardResult) -> String {
        "\(QtyFmt.qty(p.qtyBefore)) → \(QtyFmt.qty(p.qtyAfter))\(unitSuffix)"
    }

    private func previewA11y(_ p: StockCardResult) -> String {
        "Было \(QtyFmt.qty(p.qtyBefore)), станет \(QtyFmt.qty(p.qtyAfter))\(unitSuffix)"
    }

    private var primaryTitle: String {
        guard let p = model.preview else { return "Далее" }
        return (p.changed ?? false) ? "Применить" : "Закрыть"
    }

    private func primary() {
        guard let p = model.preview else {
            Task { @MainActor in await model.check() }
            return
        }
        guard p.changed ?? false else { dismiss(); return }
        Task { @MainActor in
            if let msg = await model.apply() {
                onDone(msg)
                dismiss()
            }
        }
    }
}
