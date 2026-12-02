import SwiftUI

// ============================================================================
//  Круг К: «Изменить бронь» — другой номер, даты, гости.
//  POST /api/seller/lodging-bookings/{id}/move: уходят только изменённые поля.
//  409 price_changed — подтверждение новой цены (повтор с accept_price);
//  refund_first / changed / bad_status — текст сервера.
// ============================================================================

struct LodgingBookingMoveSheet: View {
    let booking: LodgingBooking
    /// Вызывается после успешного изменения (перечитать список, показать «Бронь изменена»).
    var onDone: () -> Void = {}
    @Environment(\.dismiss) private var dismiss

    @State private var units: [LodgingUnit] = []
    @State private var unitId: Int
    @State private var from: Date
    @State private var to: Date
    @State private var adults: Int
    @State private var children: Int
    @State private var saving = false
    @State private var error: String?
    @State private var priceAsk: String?

    private let origFrom: String
    private let origTo: String

    init(booking: LodgingBooking, onDone: @escaping () -> Void = {}) {
        self.booking = booking
        self.onDone = onDone
        let f = String((booking.dateFrom ?? "").prefix(10))
        let t = String((booking.dateTo ?? "").prefix(10))
        origFrom = f
        origTo = t
        let df = KMove.date(fromYmd: f) ?? Date()
        _unitId = State(initialValue: booking.unitId ?? 0)
        _from = State(initialValue: df)
        _to = State(initialValue: KMove.date(fromYmd: t) ?? (LodgingFormat.gregorian.date(byAdding: .day, value: 1, to: df) ?? df))
        _adults = State(initialValue: max(1, booking.adults ?? 1))
        _children = State(initialValue: max(0, booking.children ?? 0))
    }

    /// Гость уже заехал: дату заезда не меняют (сервер: 409 bad_status).
    private var checkedIn: Bool { booking.status == "checked_in" }

    private var minCheckout: Date {
        let cal = LodgingFormat.gregorian
        return cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: from)) ?? from
    }

    /// Только изменённые поля.
    private var changes: [String: Any?] {
        var c: [String: Any?] = [:]
        if unitId > 0 && unitId != (booking.unitId ?? 0) { c["unit_id"] = unitId }
        let f = LodgingFormat.iso(from)
        let t = LodgingFormat.iso(to)
        if f != origFrom { c["date_from"] = f }
        if t != origTo { c["date_to"] = t }
        if adults != max(1, booking.adults ?? 1) { c["adults"] = adults }
        if children != max(0, booking.children ?? 0) { c["children"] = children }
        return c
    }

    private var valid: Bool {
        LodgingFormat.iso(to) > LodgingFormat.iso(from)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if units.count > 1 {
                        Picker("Номер", selection: $unitId) {
                            ForEach(units) { u in Text(u.unitTitle).tag(u.id) }
                        }
                    } else {
                        HStack {
                            Text("Номер")
                            Spacer()
                            Text(booking.unitTitle ?? "Объект").foregroundColor(Brand.muted)
                        }
                    }
                } header: {
                    Text("Номер")
                }
                Section("Даты") {
                    DatePicker("Заезд", selection: $from, displayedComponents: .date)
                        .disabled(checkedIn)
                    DatePicker("Выезд", selection: $to, in: minCheckout..., displayedComponents: .date)
                }
                Section("Гости") {
                    Stepper("Взрослые: \(adults)", value: $adults, in: 1...20)
                    Stepper("Дети: \(children)", value: $children, in: 0...20)
                }
                Section {
                    if let err = error {
                        Text(err).font(.footnote).foregroundColor(Brand.red)
                    }
                    if checkedIn {
                        Text("Гость уже заехал: можно изменить выезд, номер и гостей.")
                            .font(.footnote).foregroundColor(Brand.muted)
                    }
                    Button { Task { await save(accept: false) } } label: {
                        HStack {
                            Spacer()
                            if saving { ProgressView() } else { Text("Сохранить").bold() }
                            Spacer()
                        }
                    }
                    .disabled(saving || changes.isEmpty || !valid)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Brand.bg.ignoresSafeArea())
            .navigationTitle("Изменить бронь")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Отмена") { dismiss() }.disabled(saving)
                }
            }
            .task { await loadUnits() }
            .onChange(of: from) { newFrom in
                // Выезд не раньше следующего дня после заезда.
                if LodgingFormat.iso(to) <= LodgingFormat.iso(newFrom) {
                    to = LodgingFormat.gregorian.date(byAdding: .day, value: 1, to: newFrom) ?? newFrom
                }
            }
            .alert("Цена изменилась", isPresented: priceAskBinding) {
                Button("Перенести") { Task { await save(accept: true) } }
                Button("Отмена", role: .cancel) {}
            } message: {
                Text(priceAsk ?? "")
            }
        }
        .interactiveDismissDisabled(saving)
    }

    private var priceAskBinding: Binding<Bool> {
        Binding(get: { priceAsk != nil }, set: { if !$0 { priceAsk = nil } })
    }

    /// Номера для выбора: активные и посуточные (как в «Брони от стойки»); текущий — всегда в списке. Нет списка (403/404) — выбора нет.
    @MainActor private func loadUnits() async {
        do {
            let resp = try await API.shared.lodgingUnits()
            var list = (resp.items ?? []).filter { (($0.isActive ?? 0) == 1 && ($0.rentDaily ?? 1) != 0) || $0.id == (booking.unitId ?? 0) }
            if let cur = booking.unitId, cur > 0, !list.contains(where: { $0.id == cur }) {
                list = []   // текущий номер не найден — не подставляем чужой
            }
            units = list
        } catch {
            units = []
        }
    }

    @MainActor private func save(accept: Bool) async {
        guard !saving else { return }
        let body = changes
        guard !body.isEmpty else { return }
        saving = true
        error = nil
        defer { saving = false }
        do {
            try await API.shared.moveLodgingBooking(id: booking.id, changes: body, acceptPrice: accept)
            onDone()
            dismiss()
        } catch is CancellationError {
            return
        } catch {
            if !accept, let q = KMove.priceChangeQuestion(error, newKey: "total", oldKey: "old_total", verb: "Перенести") {
                priceAsk = q
                return
            }
            self.error = KMove.text(error)
        }
    }
}
