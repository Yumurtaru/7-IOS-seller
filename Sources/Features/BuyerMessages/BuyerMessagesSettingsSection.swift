import SwiftUI

// ============================================================================
//  Круг Н (П-103): «Настройки магазина» → «Принимать сообщения от покупателей»
//  (GET/POST /api/seller/settings/buyer-messages → {enabled, module_on}).
//  Блок скрыт, пока настройка не загрузилась и при ошибке GET (старый сервер — 404).
//  module_on == false — переключатель недоступен: сообщения выключены на площадке.
// ============================================================================

struct BuyerMessagesSettingsSection: View {
    @State private var loaded = false
    @State private var enabled = true
    @State private var moduleOn = true
    @State private var busy = false
    @State private var error: String?
    /// Загрузка закончилась (успех или ошибка): якорь-строка больше не нужна.
    @State private var loadDone = false

    var body: some View {
        Group {
            if loaded {
                Section {
                    Toggle("Принимать сообщения от покупателей", isOn: Binding(
                        get: { enabled },
                        set: { toggled($0) }
                    ))
                    .disabled(busy || !moduleOn)
                } footer: {
                    Text(footerText)
                }
                .listRowBackground(Brand.card)
            } else if !loadDone {
                // Пустая Group не получает .task — нужен вид-якорь, пока идёт загрузка.
                Color.clear.frame(height: 0)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
        }
        .errorAlert($error)
        .task { await load() }
    }

    private var footerText: String {
        moduleOn
            ? "Покупатели смогут написать вам с карточки заведения до заказа. Раздел — «Ещё» → «Сообщения покупателей»."
            : "Сообщения покупателей выключены на площадке"
    }

    private func load() async {
        if loaded { return }
        defer { if !Task.isCancelled { loadDone = true } }
        guard let st = try? await API.shared.buyerMessagesSetting() else { return }
        enabled = st.enabled
        moduleOn = st.moduleOn
        loaded = true
    }

    private func toggled(_ value: Bool) {
        guard !busy, moduleOn else { return }
        let previous = enabled
        enabled = value
        busy = true
        Task { @MainActor in
            do {
                let st = try await API.shared.saveBuyerMessagesSetting(enabled: value)
                enabled = st.enabled
                moduleOn = st.moduleOn
            } catch {
                enabled = previous
                self.error = error.localizedDescription
            }
            busy = false
        }
    }
}
