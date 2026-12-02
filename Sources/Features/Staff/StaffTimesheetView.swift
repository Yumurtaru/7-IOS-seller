import SwiftUI

// ============================================================================
//  Круг В (п. 16): «Табель» — отработанные часы по сотрудникам и дням за
//  период (GET /api/seller/staff/timesheet?from&to, право «Сотрудники»).
//  Только просмотр: ручная запись и правка с причиной (журнал правок) —
//  в кабинете («Персонал: табель, питание»), кнопка «Править в кабинете».
//  Период — не длиннее 93 дней (иначе 422 с текстом сервера).
// ============================================================================

@MainActor
final class StaffTimesheetModel: ObservableObject {
    /// По умолчанию — этот месяц (как кабинет: с 1-го числа по сегодня).
    @Published var sel = SRPeriodSel(code: "month") {
        didSet {
            guard sel != oldValue else { return }
            if let f = sel.from, let t = sel.to, t < f { sel.to = f }
            reload()
        }
    }
    @Published private(set) var data: HRTimesheet?
    @Published private(set) var loading = false
    @Published var state: LoadState = .idle
    private var gen = 0
    private var shown: String?
    private var task: Task<Void, Never>?

    func reload() {
        task?.cancel()
        task = Task { await self.load() }
    }

    func load() async {
        gen += 1
        let my = gen
        guard let r = CJLogic.range(code: sel.code, from: sel.from, to: sel.to) else {
            loading = false
            if data == nil { state = .idle }
            return
        }
        let tag = r.from + "|" + r.to
        if data == nil { state = .loading }
        loading = true
        let res = await CJFetch.run(permission: "Сотрудники и роли") { try await API.shared.staffTimesheet(from: r.from, to: r.to) }
        guard my == gen else { return }
        loading = false
        switch res {
        case .ok(let d):
            data = d
            shown = tag
            state = .loaded
        case .failed(let text):
            if tag != shown { data = nil; shown = nil }
            state = .failed(text)
        case .cancelled:
            if state == .loading { state = .idle }
        }
    }
}

struct StaffTimesheetView: View {
    @StateObject private var vm = StaffTimesheetModel()
    @State private var expanded: Set<Int> = []
    @State private var cabinet: PayLink?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                SRPeriodBar(sel: $vm.sel)
                if let d = vm.data {
                    SectionCard {
                        HStack {
                            Text("Всего часов").font(.subheadline).foregroundColor(Brand.muted)
                            Spacer()
                            Text(CJLogic.hours(d.totalHours)).font(.title3.weight(.bold)).foregroundColor(Brand.text)
                        }
                        .accessibilityElement(children: .combine)
                    }
                    if d.employees.isEmpty {
                        Text("За период отметок прихода нет.")
                            .font(.subheadline)
                            .foregroundColor(Brand.muted)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 24)
                    }
                    ForEach(Array(d.employees.enumerated()), id: \.offset) { pair in
                        employeeCard(pair.element, index: pair.offset)
                    }
                }
                Button {
                    if let u = URL(string: API.base + "/seller/staff-hr.php") { cabinet = PayLink(url: u) }
                } label: {
                    Label("Править в кабинете", systemImage: "safari")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.bordered)
                .tint(Brand.accent)
                .accessibilityHint("Ручная запись и правка табеля — в кабинете в браузере. Войдите, если попросит.")
                Text("Ручная запись и правка часов (с причиной и журналом правок) — в кабинете. Откроется браузер — войдите тем же логином, если попросит.")
                    .font(.caption)
                    .foregroundColor(Brand.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .background(Brand.bg.ignoresSafeArea())
        .navigationTitle("Табель")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                if vm.loading && vm.data != nil { ProgressView() }
            }
        }
        .refreshable { await vm.load() }
        .listState(vm.state, isEmpty: vm.data == nil,
                   emptyIcon: "calendar", emptyTitle: "Выберите даты периода",
                   retry: { vm.reload() })
        .task { if vm.state != .loaded { await vm.load() } }
        .sheet(item: $cabinet) { l in
            SafariView(url: l.url).ignoresSafeArea()
        }
    }

    private func employeeCard(_ e: HRTimesheetEmployee, index: Int) -> some View {
        let isOpen = expanded.contains(index)
        let hint: String = isOpen ? "Свернуть дни" : "Показать дни"
        return SectionCard {
            Button {
                if isOpen { expanded.remove(index) } else { expanded.insert(index) }
            } label: {
                HStack {
                    Text(e.name ?? "Сотрудник")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(Brand.text)
                    Spacer()
                    Text(CJLogic.hours(e.totalHours))
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(Brand.text)
                    Image(systemName: isOpen ? "chevron.up" : "chevron.down")
                        .font(.caption)
                        .foregroundColor(Brand.muted)
                }
            }
            .buttonStyle(.plain)
            .accessibilityHint(hint)
            if isOpen {
                ForEach(Array(e.days.enumerated()), id: \.offset) { pair in
                    dayBlock(pair.element)
                }
            }
        }
    }

    private func dayBlock(_ d: HRTimesheetDay) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Divider()
            HStack {
                Text(DateFmt.day(d.date)).font(.subheadline).foregroundColor(Brand.text)
                Spacer()
                Text(CJLogic.hours(d.hours)).font(.subheadline).foregroundColor(Brand.text)
            }
            ForEach(Array(d.records.enumerated()), id: \.offset) { pair in
                recordRow(pair.element)
            }
        }
    }

    private func recordRow(_ r: HRTimesheetRecord) -> some View {
        let outText = r.isOpen == true ? "на смене" : DateFmt.time(r.outAt)
        var marks: [String] = []
        if r.edited == true { marks.append("правка") }
        if r.autoClosed == true { marks.append("закрыто автоматически") }
        if r.source == "manual" { marks.append("вручную") }
        return VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text("\(DateFmt.time(r.inAt)) — \(outText)")
                    .font(.caption)
                    .foregroundColor(r.isOpen == true ? Brand.green : Brand.text)
                Spacer()
                Text(CJLogic.hours(r.hours)).font(.caption).foregroundColor(Brand.muted)
            }
            if !marks.isEmpty {
                Text(marks.joined(separator: " · ")).font(.caption2).foregroundColor(SR.warningBadge)
            }
            if let n = r.note, !n.isEmpty {
                Text(n).font(.caption2).foregroundColor(Brand.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.leading, 8)
        .accessibilityElement(children: .combine)
    }
}
