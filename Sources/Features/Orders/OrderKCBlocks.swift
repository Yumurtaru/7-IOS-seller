import SwiftUI

// ============================================================================
//  Круг Б — блоки карточки заказа, как в кабинете:
//   • «Снять курьера» — POST /api/v1/seller/orders/{id}/courier/release
//     (курьер назначен, заказ «Готов» / «В доставке», право «Курьеры»);
//   • «Кешбэк покупателю» — блок cashback заказа (А5452) и «Начислить кешбэк»
//     (POST /api/seller/orders/{id}/award-cashback, право «Начислять и списывать бонусы»).
//  Тексты — как в кабинете (seller.js, seller-kit.js) и на Android.
// ============================================================================

struct OrderCourierReleaseBlock: View {
    let order: OrderDetail
    let orderId: Int
    /// Заказ изменился — перечитать карточку и список.
    let onDone: (_ notice: String?, _ error: String?) -> Void
    @State private var confirm = false
    @State private var busy = false

    static func visible(_ o: OrderDetail) -> Bool {
        (o.courierId ?? 0) > 0 && ["ready", "in_delivery"].contains(o.status ?? "")
            && o.poolCall?.call?.isLive != true && Session.shared.can("couriers")
    }

    var body: some View {
        Button(role: .destructive) { confirm = true } label: {
            HStack {
                Label("Снять курьера", systemImage: "person.crop.circle.badge.xmark")
                Spacer()
                if busy { ProgressView() }
            }
            .font(.subheadline.weight(.semibold))
            .padding(14)
            .frame(maxWidth: .infinity)
            .background(Brand.card)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .foregroundColor(Brand.red)
        .disabled(busy)
        .alert("Снять курьера?", isPresented: $confirm) {
            Button("Снять курьера", role: .destructive) { release() }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Заказ вернётся в список свободных, курьер его больше не увидит.")
        }
    }

    private func release() {
        guard !busy else { return }
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                try await API.shared.releaseOrderCourier(orderId: orderId)
                onDone("Курьер снят", nil)
            } catch {
                // 409 «сначала проведите инкассацию» / «заказ уже изменился» — текстом сервера.
                onDone(nil, error.localizedDescription)
            }
        }
    }
}

struct OrderCashbackCard: View {
    let block: OrderCashbackBlock
    let orderId: Int
    let onDone: (_ notice: String?, _ error: String?) -> Void
    @State private var confirm = false
    @State private var busy = false

    private var headColor: Color {
        switch block.status {
        case "given": return Brand.green
        case "pending": return Brand.text
        default: return Brand.red
        }
    }

    var body: some View {
        SectionCard {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text("Кешбэк покупателю:").font(.subheadline).foregroundColor(Brand.text)
                Text(block.headline).font(.subheadline.weight(.semibold)).foregroundColor(headColor)
            }
            if block.status != "given", let why = block.reasonText, !why.isEmpty {
                Text(why).font(.caption).foregroundColor(Brand.muted)
            }
            if block.canAward == true {
                Button { confirm = true } label: {
                    HStack {
                        Text("Начислить кешбэк \(Money.rub(block.amount ?? 0))").font(.subheadline.weight(.semibold))
                        Spacer()
                        if busy { ProgressView() }
                    }
                }
                .buttonStyle(.borderless)
                .disabled(busy)
            }
        }
        .alert("Начислить кешбэк?", isPresented: $confirm) {
            Button("Начислить") { award() }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Клиент получит бонусные баллы за этот чек. Начисление записывается в журнал действий.")
        }
    }

    private func award() {
        guard !busy else { return }
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                let r = try await API.shared.awardOrderCashback(orderId: orderId)
                onDone(r.awarded == true ? "Кешбэк начислен" : (r.cashback?.reasonText ?? "Кешбэк не начислен"), nil)
            } catch {
                onDone(nil, error.localizedDescription)
            }
        }
    }
}
