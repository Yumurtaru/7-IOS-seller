import SwiftUI

// ============================================================================
//  П-105: «Настройки магазина» → «Скрывать товары без остатка».
//  GET /api/seller/settings → hide_out_of_stock (bool; поля нет — старый сервер,
//  переключатель не показываем). POST /api/seller/settings/hide-out-of-stock {"enabled"}.
// ============================================================================

/// hide_out_of_stock из GET /api/seller/settings (на верхнем уровне или в shop). Не падает на любом теле.
struct HideOutOfStockState: Decodable {
    let value: Bool?

    enum CodingKeys: String, CodingKey { case hideOutOfStock = "hide_out_of_stock", enabled, shop }

    init(from decoder: Decoder) throws {
        let c = try? decoder.container(keyedBy: CodingKeys.self)
        var v: Bool?
        if let c = c {
            v = ((try? c.decodeIfPresent(LenientBool.self, forKey: .hideOutOfStock)) ?? nil)?.wrappedValue
            if v == nil {
                v = ((try? c.decodeIfPresent(LenientBool.self, forKey: .enabled)) ?? nil)?.wrappedValue
            }
            if v == nil, let shop = try? c.nestedContainer(keyedBy: CodingKeys.self, forKey: .shop) {
                v = ((try? shop.decodeIfPresent(LenientBool.self, forKey: .hideOutOfStock)) ?? nil)?.wrappedValue
            }
        }
        value = v
    }
}

extension API {
    func hideOutOfStockState() async throws -> HideOutOfStockState {
        try await get("api/seller/settings", as: HideOutOfStockState.self)
    }

    func saveHideOutOfStock(enabled: Bool) async throws -> HideOutOfStockState {
        try await post("api/seller/settings/hide-out-of-stock", body: ["enabled": enabled],
                       as: HideOutOfStockState.self)
    }
}

struct HideOutOfStockSection: View {
    @State private var loaded = false
    @State private var hide = false
    @State private var busy = false
    @State private var forbidden = false
    @State private var error: String?
    @State private var loadDone = false

    var body: some View {
        Group {
            if loaded {
                Section {
                    Toggle("Скрывать товары без остатка", isOn: Binding(
                        get: { hide },
                        set: { toggled($0) }
                    ))
                    .disabled(busy || forbidden || !Session.shared.can("settings"))
                } footer: {
                    Text(footerText)
                }
                .listRowBackground(Brand.card)
            } else if !loadDone {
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
        let base = "Товары с нулевым остатком не видны покупателям на сайте и в приложении. Блюда, услуги и наборы не скрываются. Товар вернётся сам, когда остаток пополнится"
        if forbidden || !Session.shared.can("settings") {
            return "Нужно право «Настройки»\n\(base)"
        }
        return base
    }

    private func load() async {
        if loaded { return }
        defer { if !Task.isCancelled { loadDone = true } }
        guard let st = try? await API.shared.hideOutOfStockState(), let v = st.value else { return }
        hide = v
        loaded = true
    }

    private func toggled(_ value: Bool) {
        guard !busy else { return }
        let previous = hide
        hide = value
        busy = true
        Task { @MainActor in
            do {
                let st = try await API.shared.saveHideOutOfStock(enabled: value)
                hide = st.value ?? value
            } catch {
                hide = previous
                if case APIError.http(403) = error { forbidden = true }
                self.error = error.localizedDescription
            }
            busy = false
        }
    }
}
