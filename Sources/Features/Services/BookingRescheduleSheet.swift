import SwiftUI

// ============================================================================
//  Круг К: «Перенос записи» — выбор даты и свободного окна той же услуги,
//  POST /api/seller/bookings/order/{order}/reschedule. Мастер прежний (сервер
//  оставляет его сам, как в кабинете на сайте). Окна — GET /api/seller/slots.
// ============================================================================

/// Кнопка «Перенести запись» со своим листом (в строке записи).
struct BookingRescheduleButton: View {
    let booking: Booking
    var onDone: () -> Void = {}
    @State private var show = false

    var body: some View {
        Button { show = true } label: {
            Text("Перенести запись")
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(Brand.chip)
                .foregroundColor(Brand.text)
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $show) {
            BookingRescheduleSheet(booking: booking, onDone: onDone)
        }
    }
}

struct BookingRescheduleSheet: View {
    let booking: Booking
    var onDone: () -> Void = {}
    @Environment(\.dismiss) private var dismiss

    @State private var day: Date
    @State private var slots: [ServiceSlot] = []
    @State private var loading = false
    @State private var loadError: String?
    @State private var pickedId: Int?
    @State private var saving = false
    @State private var error: String?
    @State private var priceAsk: String?
    @State private var loadGen = 0

    init(booking: Booking, onDone: @escaping () -> Void = {}) {
        self.booking = booking
        self.onDone = onDone
        _day = State(initialValue: KMove.date(fromYmd: booking.date) ?? Date())
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Сейчас") {
                    Text(currentText).font(.subheadline).foregroundColor(Brand.text)
                }
                Section("Новая дата") {
                    DatePicker("Дата", selection: $day, in: Date()..., displayedComponents: .date)
                }
                Section {
                    slotsBlock
                } header: {
                    Text("Свободное время")
                } footer: {
                    Text("Клиент получит уведомление о новом времени.")
                }
                if let err = error {
                    Section { Text(err).font(.footnote).foregroundColor(Brand.red) }
                }
                Section {
                    Button { Task { await save(accept: false) } } label: {
                        HStack {
                            Spacer()
                            if saving { ProgressView() } else { Text("Перенести").bold() }
                            Spacer()
                        }
                    }
                    .disabled(saving || pickedId == nil)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Brand.bg.ignoresSafeArea())
            .navigationTitle("Перенос записи")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Отмена") { dismiss() }.disabled(saving)
                }
            }
            .task(id: LodgingFormat.iso(day)) { await loadSlots() }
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

    private var currentText: String {
        var parts: [String] = []
        parts.append("\(DateFmt.day(booking.date)) \(DateFmt.time(booking.timeStart))")
        if let s = booking.service, !s.isEmpty { parts.append(s) }
        if let c = booking.client, !c.isEmpty { parts.append(c) }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private var slotsBlock: some View {
        if (booking.serviceId ?? 0) <= 0 {
            Text("Не хватает данных об услуге — обновите список записей и повторите.")
                .font(.footnote).foregroundColor(Brand.muted)
        } else if loading {
            HStack { Spacer(); ProgressView(); Spacer() }
        } else if let e = loadError {
            VStack(alignment: .leading, spacing: 6) {
                Text(e).font(.footnote).foregroundColor(Brand.red)
                Button("Повторить") { Task { await loadSlots() } }
            }
        } else if slots.isEmpty {
            Text("На эту дату свободных окон нет. Выберите другой день или сначала создайте расписание.")
                .font(.footnote).foregroundColor(Brand.muted)
        } else {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 8)], spacing: 8) {
                ForEach(slots) { s in
                    slotButton(s)
                }
            }
        }
    }

    private func slotButton(_ s: ServiceSlot) -> some View {
        let on = pickedId == s.slotId
        return Button {
            pickedId = s.slotId
        } label: {
            Text(DateFmt.time(s.timeStart))
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .background(on ? Brand.accent : Brand.chip)
                .foregroundColor(on ? Brand.onFill : Brand.text)
                .clipShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.borderless)
    }

    /// Окно подходит: не текущее, открыто, мест хватает на гостей брони, время не прошло.
    private func isFree(_ s: ServiceSlot) -> Bool {
        if s.slotId <= 0 || s.slotId == (booking.slotId ?? 0) { return false }
        if s.isAvailable == false || s.closedBySeller == true { return false }
        let need = max(1, booking.guests ?? 1)
        let cap = max(1, s.capacity ?? 1)
        if cap > 1 {
            if cap - max(0, s.booked ?? 0) < need { return false }
        } else if (s.orderId ?? 0) > 0 {
            return false
        }
        // Окно «до полуночи» (time_end 00:00[:00]) заканчивается в конце дня, а не в его начале.
        if let d = s.date, let t = s.timeEnd, !t.isEmpty, !t.hasPrefix("00:00") {
            let full = t.count == 5 ? t + ":00" : String(t.prefix(8))
            if let end = ShopTime.wallDate(d + " " + full), end <= Date() { return false }
        }
        return true
    }

    @MainActor private func loadSlots() async {
        pickedId = nil
        guard let sid = booking.serviceId, sid > 0 else { slots = []; return }
        loadGen += 1
        let my = loadGen
        let ymd = LodgingFormat.iso(day)
        loading = true
        loadError = nil
        defer { if my == loadGen { loading = false } }
        do {
            let all = try await API.shared.slots(serviceId: sid, from: ymd, to: ymd)
            guard my == loadGen else { return }
            slots = all.filter { isFree($0) }
        } catch is CancellationError {
            return
        } catch {
            guard my == loadGen else { return }
            slots = []
            loadError = "Не удалось загрузить окна: \(error.localizedDescription)"
        }
    }

    @MainActor private func save(accept: Bool) async {
        guard !saving, let slot = pickedId, let oid = booking.orderId, oid > 0 else { return }
        saving = true
        error = nil
        defer { saving = false }
        do {
            try await API.shared.rescheduleBooking(orderId: oid, slotId: slot, acceptPrice: accept)
            onDone()
            dismiss()
        } catch is CancellationError {
            return
        } catch {
            if !accept, let q = KMove.priceChangeQuestion(error, newKey: "price", oldKey: "old_price", verb: "Перенести") {
                priceAsk = q
                return
            }
            self.error = KMove.text(error)
            // Окно могли занять или закрыть — перечитываем окна.
            await loadSlots()
        }
    }
}
