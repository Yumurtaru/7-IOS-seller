import SwiftUI

// ============================================================================
//  Круг К: «Период…» в списке записей — GET /api/seller/bookings?from=&to=
//  (до 31 дня). Чип со своим листом; без выбора список — как раньше.
// ============================================================================

struct BookingPeriodChip: View {
    /// Выбранный период (ГГГГ-ММ-ДД) или nil.
    let from: String?
    let to: String?
    let onApply: (String, String) -> Void
    let onReset: () -> Void
    @State private var show = false

    private var title: String {
        guard let f = from, let t = to else { return "Период…" }
        return "\(DateFmt.dayMonth(f)) – \(DateFmt.dayMonth(t))"
    }

    var body: some View {
        FilterChip(title: title, selected: from != nil && to != nil) { show = true }
            .sheet(isPresented: $show) {
                BookingPeriodSheet(from: from, to: to, onApply: onApply, onReset: onReset)
            }
    }
}

struct BookingPeriodSheet: View {
    let onApply: (String, String) -> Void
    let onReset: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var start: Date
    @State private var end: Date

    /// Не больше 31 дня подряд (сервер: до 31 дня).
    static let maxDays = 31

    init(from: String?, to: String?, onApply: @escaping (String, String) -> Void, onReset: @escaping () -> Void) {
        self.onApply = onApply
        self.onReset = onReset
        let today = Date()
        _start = State(initialValue: KMove.date(fromYmd: from) ?? today)
        _end = State(initialValue: KMove.date(fromYmd: to) ?? today)
    }

    /// Дней в периоде включительно.
    private var span: Int {
        let cal = LodgingFormat.gregorian
        let a = cal.startOfDay(for: start)
        let b = cal.startOfDay(for: end)
        return (cal.dateComponents([.day], from: a, to: b).day ?? 0) + 1
    }

    private var valid: Bool { span >= 1 && span <= Self.maxDays }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    DatePicker("С", selection: $start, displayedComponents: .date)
                    DatePicker("По", selection: $end, in: start..., displayedComponents: .date)
                } footer: {
                    if span > Self.maxDays {
                        Text("Период — не больше 31 дня").foregroundColor(Brand.red)
                    } else {
                        Text("Записи с датой визита в выбранные дни (до 31 дня).")
                    }
                }
                Section {
                    Button {
                        onApply(LodgingFormat.iso(start), LodgingFormat.iso(end))
                        dismiss()
                    } label: {
                        HStack { Spacer(); Text("Показать").bold(); Spacer() }
                    }
                    .disabled(!valid)
                    Button(role: .destructive) {
                        onReset()
                        dismiss()
                    } label: {
                        HStack { Spacer(); Text("Сбросить период"); Spacer() }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Brand.bg.ignoresSafeArea())
            .navigationTitle("Период")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) { Button("Отмена") { dismiss() } }
            }
            .onChange(of: start) { newStart in
                if end < newStart { end = newStart }
            }
        }
    }
}
