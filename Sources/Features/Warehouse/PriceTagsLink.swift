import SwiftUI

// ============================================================================
//  Круг Б: «Ценники» — печать ценников рисует кабинет (seller_price_tags.php),
//  на телефоне её не повторяем: открываем страницу кабинета во встроенном
//  браузере (SFSafariViewController). Вход в кабинет у браузера свой — если
//  попросит, войти тем же логином.
// ============================================================================

enum PriceTagsLink {
    static let url = URL(string: API.base + "/seller/price-tags.php")
    static let hint = "Откроется кабинет в браузере — войдите, если попросит."
}

/// Строка меню / кнопка «Ценники» (или «Напечатать ценники» после переоценки).
struct PriceTagsButton: View {
    var title: String = "Ценники"
    var systemImage: String = "tag.square"
    @State private var link: PayLink?

    var body: some View {
        Button {
            if let u = PriceTagsLink.url { link = PayLink(url: u) }
        } label: {
            Label(title, systemImage: systemImage)
        }
        .accessibilityHint(PriceTagsLink.hint)
        .sheet(item: $link) { l in
            SafariView(url: l.url).ignoresSafeArea()
        }
    }
}
