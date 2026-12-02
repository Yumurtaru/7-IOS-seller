import SwiftUI

// ============================================================================
//  Круг В (п. 16): «Чаевые» — отчёт за период по сотрудникам и по дням
//  (GET /api/seller/tips/report?from&to, право «Финансы»; только у ресторана,
//  как пункт кабинета). Только просмотр: настройки распределения — в кабинете.
//  Тексты — как в кабинете (seller-hallmoney.js).
// ============================================================================

@MainActor
final class TipsReportModel: ObservableObject {
    @Published var sel = SRPeriodSel(code: "month") {
        didSet {
            guard sel != oldValue else { return }
            if let f = sel.from, let t = sel.to, t < f { sel.to = f }
            reload()
        }
    }
    @Published private(set) var data: TipsReport?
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
        let res = await CJFetch.run(permission: "Финансы") { try await API.shared.tipsReport(from: r.from, to: r.to) }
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

struct TipsReportView: View {
    @StateObject private var vm = TipsReportModel()

    private static let modes: [String: String] = [
        "personal": "Лично тому, кто обслуживал (без адресата — поровну между сменой)",
        "pool_equal": "Общий котёл смены — поровну между сотрудниками",
        "pool_roles": "Общий котёл смены — по долям ролей",
    ]

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                SRPeriodBar(sel: $vm.sel)
                if let d = vm.data {
                    totals(d)
                    if let m = d.mode, let text = Self.modes[m] {
                        Text("Распределение: \(text)")
                            .font(.caption)
                            .foregroundColor(Brand.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if d.employees.isEmpty {
                        Text("За период чаевых не было.")
                            .font(.subheadline)
                            .foregroundColor(Brand.muted)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 24)
                    } else {
                        SectionCard(title: "Сотрудники") {
                            ForEach(Array(d.employees.enumerated()), id: \.offset) { pair in
                                employeeRow(pair.element)
                                if pair.offset < d.employees.count - 1 { Divider() }
                            }
                        }
                    }
                    if !d.byDay.isEmpty {
                        SectionCard(title: "По дням") {
                            ForEach(Array(d.byDay.enumerated()), id: \.offset) { pair in
                                let x = pair.element
                                HStack {
                                    Text(DateFmt.day(x.date)).font(.subheadline).foregroundColor(Brand.text)
                                    Spacer()
                                    Text("\(x.count ?? 0) шт. · \(Money.rub(x.gross ?? 0))")
                                        .font(.subheadline).foregroundColor(Brand.text)
                                }
                                .accessibilityElement(children: .combine)
                            }
                        }
                    }
                    Text("Настройки распределения чаевых — в кабинете на сайте.")
                        .font(.caption)
                        .foregroundColor(Brand.muted)
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .background(Brand.bg.ignoresSafeArea())
        .navigationTitle("Чаевые")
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
    }

    private func totals(_ d: TipsReport) -> some View {
        let t = d.totals
        return LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
            SRMetricTile(label: "Всего", value: Money.rub(t?.gross ?? 0), sub: Text("\(t?.count ?? 0) шт."))
            SRMetricTile(label: "Удержано", value: Money.rub(t?.fee ?? 0))
            SRMetricTile(label: "К выдаче", value: Money.rub(t?.net ?? 0))
            SRMetricTile(label: "Без адресата", value: Money.rub(d.unassigned ?? 0))
        }
    }

    private func employeeRow(_ e: TipsEmployeeRow) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(e.name ?? "Сотрудник")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(Brand.text)
                Spacer()
                Text(Money.rub(e.net ?? 0))
                    .font(.subheadline.weight(.bold))
                    .foregroundColor(Brand.text)
            }
            Text("Лично \(Money.rub(e.personal ?? 0)) · из котла \(Money.rub(e.pool ?? 0)) · всего \(Money.rub(e.gross ?? 0))")
                .font(.caption).foregroundColor(Brand.text)
                .fixedSize(horizontal: false, vertical: true)
            Text("Удержано \(Money.rub(e.fee ?? 0)) · к выдаче \(Money.rub(e.net ?? 0)) · \(e.count ?? 0) шт.")
                .font(.caption).foregroundColor(Brand.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}
