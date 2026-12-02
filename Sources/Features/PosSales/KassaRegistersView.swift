import SwiftUI

// ============================================================================
//  Круг Б: «Кассы» — только чтение (seller_pos_registers.php, право «Настройки»
//  или владелец): кассы организации (в сети, смена, продажи за сегодня,
//  предупреждения) и смены с расхождением наличных. Переименование и
//  отключение касс — в кабинете (только владелец).
// ============================================================================

@MainActor
final class KassaRegistersModel: ObservableObject {
    @Published var registers: [KassaRegister] = []
    @Published var warnings: [KassaWarning] = []
    @Published var regState: LoadState = .idle
    @Published var shifts: [KassaShift] = []
    @Published var shiftState: LoadState = .idle
    @Published var hasMoreShifts = false
    @Published var loadingMore = false
    private var shiftPage = 1

    func loadRegisters() async {
        if registers.isEmpty { regState = .loading }
        do {
            let p = try await API.shared.kassaRegisters()
            registers = p.items ?? []
            warnings = p.warnings ?? []
            regState = .loaded
        } catch is CancellationError {
            if regState == .loading { regState = .idle }
        } catch {
            regState = .failed(error.localizedDescription)
        }
    }

    func loadShifts() async {
        if shifts.isEmpty { shiftState = .loading }
        do {
            let p = try await API.shared.kassaShifts(page: 1)
            shifts = p.items ?? []
            shiftPage = 1
            hasMoreShifts = (p.pages ?? 1) > 1
            shiftState = .loaded
        } catch is CancellationError {
            if shiftState == .loading { shiftState = .idle }
        } catch {
            shiftState = .failed(error.localizedDescription)
        }
    }

    func moreShifts() async {
        guard hasMoreShifts, !loadingMore else { return }
        loadingMore = true; defer { loadingMore = false }
        do {
            let p = try await API.shared.kassaShifts(page: shiftPage + 1)
            shifts.append(contentsOf: p.items ?? [])
            shiftPage += 1
            hasMoreShifts = shiftPage < (p.pages ?? shiftPage)
        } catch {
            // «Показать ещё» останется — можно нажать снова.
        }
    }
}

struct KassaRegistersView: View {
    @StateObject private var vm = KassaRegistersModel()
    @State private var tab = 0

    var body: some View {
        VStack(spacing: 0) {
            Picker("Раздел", selection: $tab) {
                Text("Кассы").tag(0)
                Text("Смены").tag(1)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16).padding(.vertical, 8)
            if tab == 0 { registersList } else { shiftsList }
        }
        .background(Brand.bg.ignoresSafeArea())
        .navigationTitle("Кассы")
        .navigationBarTitleDisplayMode(.inline)
        .task { if vm.regState != .loaded { await vm.loadRegisters() } }
        .task(id: tab) { if tab == 1 && vm.shiftState != .loaded { await vm.loadShifts() } }
    }

    private var registersList: some View {
        List {
            if !vm.warnings.isEmpty {
                Section {
                    ForEach(Array(vm.warnings.enumerated()), id: \.offset) { pair in
                        Text(pair.element.text).font(.footnote).foregroundColor(Brand.amber)
                    }
                }
                .listRowBackground(Brand.card)
            }
            Section {
                ForEach(vm.registers) { r in
                    registerRow(r)
                }
            } footer: {
                if !vm.registers.isEmpty {
                    Text("Переименовать или отключить кассу может владелец в кабинете на сайте.")
                }
            }
            .listRowBackground(Brand.card)
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .refreshable { await vm.loadRegisters() }
        .listState(vm.regState, isEmpty: vm.registers.isEmpty,
                   emptyIcon: "desktopcomputer", emptyTitle: "Касс пока нет — они появятся после первого входа кассы",
                   retry: { Task { await vm.loadRegisters() } })
    }

    private func registerRow(_ r: KassaRegister) -> some View {
        let nm: String = (r.name ?? "").isEmpty ? "" : " · " + (r.name ?? "")
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Касса №\(r.number ?? 0)\(nm)")
                    .font(.subheadline.weight(.semibold)).foregroundColor(Brand.text)
                Spacer()
                if r.status == "disabled" {
                    StatusBadge(text: "Отключена", color: Brand.muted)
                } else {
                    StatusBadge(text: r.online == true ? "В сети" : "Не в сети",
                                color: r.online == true ? Brand.green : Brand.muted)
                }
            }
            if r.online != true && r.status != "disabled", let seen = r.lastSeen, !seen.isEmpty {
                Text("Была в сети: \(DateFmt.short(seen))").font(.caption).foregroundColor(Brand.muted)
            }
            if r.shiftOpen == true {
                Text("Смена открыта").font(.caption).foregroundColor(Brand.green)
            }
            Text("Сегодня: \(Money.rub(r.todaySales ?? 0)) · чеков: \(r.todayReceipts ?? 0)")
                .font(.caption).foregroundColor(Brand.muted)
            if r.deviceClash == true {
                Text("Код кассы используется на другом компьютере").font(.caption).foregroundColor(Brand.red)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    private var shiftsList: some View {
        List {
            Section {
                ForEach(vm.shifts) { s in
                    shiftRow(s)
                }
                if vm.hasMoreShifts {
                    Button {
                        Task { await vm.moreShifts() }
                    } label: {
                        HStack { Spacer(); if vm.loadingMore { ProgressView() } else { Text("Показать ещё") }; Spacer() }
                    }
                    .font(.footnote.weight(.semibold))
                }
            } footer: {
                if !vm.shifts.isEmpty { Text("Смены за последние 30 дней") }
            }
            .listRowBackground(Brand.card)
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .refreshable { await vm.loadShifts() }
        .listState(vm.shiftState, isEmpty: vm.shifts.isEmpty,
                   emptyIcon: "clock", emptyTitle: "Смен за 30 дней нет",
                   retry: { Task { await vm.loadShifts() } })
    }

    private func shiftRow(_ s: KassaShift) -> some View {
        let diff = s.diff ?? 0
        let who = (s.cashier ?? "").isEmpty ? "" : " · \(s.cashier ?? "")"
        let opened = (s.openedAt ?? "").isEmpty ? "" : "Открыта \(DateFmt.short(s.openedAt))"
        let closed = (s.closedAt ?? "").isEmpty ? " · не закрыта" : " · закрыта \(DateFmt.short(s.closedAt))"
        // Номера нет — по названию кассы, иначе просто «Касса» (не «Касса №0»).
        let regName = (s.registerName ?? "").trimmingCharacters(in: .whitespaces)
        let regTitle = (s.registerNumber ?? 0) > 0 ? "Касса №\(s.registerNumber ?? 0)" : (regName.isEmpty ? "Касса" : regName)
        // Открытая смена: «посчитано» и расхождение ещё не известны — «—», а не «0 ₽».
        let counted = s.countedCash.map { Money.rub($0) } ?? "—"
        let expected = s.expectedCash.map { Money.rub($0) } ?? "—"
        return VStack(alignment: .leading, spacing: 4) {
            Text("\(regTitle)\(who)")
                .font(.subheadline.weight(.semibold)).foregroundColor(Brand.text)
            Text(opened + closed).font(.caption).foregroundColor(Brand.muted)
            Text("Наличными \(Money.rub(s.cashSales ?? 0)) · картой \(Money.rub(s.cardSales ?? 0)) · чеков: \(s.receipts ?? 0)")
                .font(.caption).foregroundColor(Brand.muted)
            if s.expectedCash != nil || s.countedCash != nil {
                Text("Ожидалось в кассе \(expected) · посчитано \(counted)")
                    .font(.caption).foregroundColor(Brand.muted)
            }
            if s.diff != nil && diff != 0 {
                Text("Расхождение \(diff > 0 ? "+" : "")\(Money.rub(diff))")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(diff > 0 ? Brand.green : Brand.red)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}
