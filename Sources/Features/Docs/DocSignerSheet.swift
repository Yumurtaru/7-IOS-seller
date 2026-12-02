import SwiftUI

// ============================================================================
//  Круг Б (К-71): «Подпись второго сотрудника» под складским документом.
//  Владелец в кабинете включил второго подписанта для прихода/списания —
//  проведение без подписи сервер отклоняет 409 second_signer_required. Здесь:
//  GET /stock-documents/{id}/signers → выбор сотрудника + его PIN → вызывающий
//  повторяет проведение с confirm {employee_id, pin} (новый ключ повтора).
//  Тексты — общие с Android (kC_seller_texts.md).
// ============================================================================

/// Цель листа подписи: документ и что повторить с подписью.
struct DocSignerTarget: Identifiable {
    let docId: Int
    /// id = номер документа: Binding листа пересоздаёт цель на каждом кадре — с UUID лист мигал бы.
    var id: Int { docId }
}

struct DocSignerSheet: View {
    let docId: Int
    /// Повтор проведения с подписью: nil — успех (лист закрывается), иначе текст ошибки (лист остаётся).
    let submit: (_ confirm: [String: Any]) async -> String?
    var onSigned: () -> Void = {}
    /// Закрыли «Отменой» без подписи — вызывающий объясняет, что дальше.
    var onCancel: () -> Void = {}

    @Environment(\.dismiss) private var dismiss
    @State private var signers: [StockDocSigner] = []
    @State private var loadState: LoadState = .idle
    @State private var picked: Int = 0
    @State private var pin = ""
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("Для проведения нужна подпись второго сотрудника — не того, кто создал документ. Выберите сотрудника и введите его PIN.")
                        .font(.callout).foregroundColor(Brand.text)
                }
                .listRowBackground(Brand.card)
                Section {
                    switch loadState {
                    case .loading, .idle:
                        HStack { Spacer(); ProgressView(); Spacer() }
                    case .failed(let msg):
                        Button { Task { await load() } } label: {
                            Text("Сотрудники не загрузились: \(msg) · Повторить")
                                .font(.footnote).foregroundColor(Brand.red)
                        }
                    case .loaded:
                        if signers.isEmpty {
                            Text("Нет сотрудников с PIN. Задайте PIN сотруднику в разделе «Сотрудники» или пусть документ проведёт другой пользователь кабинета.")
                                .font(.footnote).foregroundColor(Brand.amber)
                        } else {
                            Picker("Сотрудник", selection: $picked) {
                                Text("Не выбран").tag(0)
                                ForEach(signers) { s in
                                    Text(label(s)).tag(s.id)
                                }
                            }
                            SecureField("PIN сотрудника", text: Binding(
                                get: { pin },
                                set: { pin = String($0.filter { $0.isASCII && $0.isNumber }.prefix(12)) }
                            ))
                            .keyboardType(.numberPad)
                            .textContentType(.oneTimeCode)
                            .accessibilityLabel("PIN сотрудника")
                        }
                    }
                }
                .listRowBackground(Brand.card)
                if let e = error {
                    Section { Text(e).font(.footnote).foregroundColor(Brand.red) }
                        .listRowBackground(Brand.card)
                }
                Section {
                    Button {
                        Task { await sign() }
                    } label: {
                        HStack {
                            Spacer()
                            if busy { ProgressView() } else { Text("Подписать и провести").bold() }
                            Spacer()
                        }
                    }
                    .disabled(busy || picked == 0 || pin.count < 4)
                }
                .listRowBackground(Brand.card)
            }
            .scrollContentBackground(.hidden)
            .background(Brand.bg.ignoresSafeArea())
            .navigationTitle("Подпись второго сотрудника")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { onCancel(); dismiss() }.disabled(busy)
                }
            }
            .interactiveDismissDisabled(busy)
            .task { if loadState != .loaded { await load() } }
        }
    }

    private func label(_ s: StockDocSigner) -> String {
        let n = s.name ?? "Сотрудник"
        if let p = s.position, !p.isEmpty { return "\(n) · \(p)" }
        return n
    }

    @MainActor private func load() async {
        loadState = .loading
        do {
            signers = try await API.shared.documentSigners(id: docId)
            if signers.count == 1, let only = signers.first { picked = only.id }
            loadState = .loaded
        } catch is CancellationError {
            loadState = .idle
        } catch {
            loadState = .failed(error.localizedDescription)
        }
    }

    @MainActor private func sign() async {
        guard !busy, picked > 0 else { return }
        busy = true
        error = nil
        let conf = API.signerConfirm(employeeId: picked, pin: pin)
        let fail = await submit(conf)
        busy = false
        if let fail {
            error = fail
            pin = ""   // неверный PIN — ввести заново
        } else {
            onSigned()
            dismiss()
        }
    }
}
