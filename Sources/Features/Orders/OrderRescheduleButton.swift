import SwiftUI

// ============================================================================
//  Круг К: «Перенести запись» в карточке заказа-записи (is_appointment).
//  В карточке заказа нет услуги и окна, поэтому запись находим в списке
//  GET /api/seller/bookings по номеру заказа и открываем тот же лист переноса,
//  что и в «Записях».
// ============================================================================

struct OrderRescheduleButton: View {
    let orderId: Int
    var onDone: () -> Void = {}

    @State private var found: Booking?
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { Task { await open() } } label: {
                HStack {
                    Spacer()
                    if busy { ProgressView() } else { Text("Перенести запись").font(.headline) }
                    Spacer()
                }
                .padding(.vertical, 12)
                .background(Brand.chip)
                .foregroundColor(Brand.text)
                .clipShape(RoundedRectangle(cornerRadius: 12))
            }
            .buttonStyle(.plain)
            .disabled(busy)
            if let e = error {
                Text(e).font(.footnote).foregroundColor(Brand.red)
            }
        }
        .sheet(item: $found) { b in
            BookingRescheduleSheet(booking: b, onDone: onDone)
        }
    }

    @MainActor private func open() async {
        guard !busy else { return }
        busy = true
        error = nil
        defer { busy = false }
        do {
            let all = try await API.shared.bookingsPeriod(status: nil, from: nil, to: nil)
            if let b = all.first(where: { ($0.orderId ?? 0) == orderId }) {
                found = b
            } else {
                error = "Запись не найдена в списке — обновите «Записи» и повторите"
            }
        } catch is CancellationError {
            return
        } catch {
            self.error = KMove.text(error)
        }
    }
}
