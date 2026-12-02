import SwiftUI

// ============================================================================
//  Круг Б: деньги своих курьеров — как в кабинете (seller_couriers.php).
//   • ставка за доставленный заказ: GET|PUT /api/v1/seller/couriers/settings
//     (менять — владелец или право «Финансы», иначе только просмотр);
//   • «Выплатить чаевые»: POST /couriers/{id}/tips-settle (долг tips_owed);
//   • «Сдача наличных»: GET /courier-handovers, …/{id}/confirm {taken}, …/{id}/reject {note}.
//  Тексты — общие с Android (kC_seller_texts.md). Отказы сервера — его текстом.
// ============================================================================

@MainActor
final class CourierMoneyModel: ObservableObject {
    @Published var fee: CourierFeeSettings?
    @Published var feeError: String?
    @Published var handovers: [CourierHandover] = []
    @Published var handoversLoaded = false
    @Published var handoversError: String?
    @Published var busy = false
    @Published var error: String?
    @Published var notice: String?
    /// Круг И: сервер ответил 409 amount_changed — сумма чаевых успела измениться, нужно переспросить.
    @Published var tipsAmountChanged = false
    // Окна ввода (CourierMoneyAlerts).
    @Published var editingFee = false
    @Published var feeText = ""
    @Published var accepting: CourierHandover?
    @Published var rejecting: CourierHandover?
    @Published var takenText = ""
    @Published var noteText = ""

    /// Ставку меняет владелец или сотрудник с правом «Финансы» (как сервер).
    var canEditFee: Bool { Session.shared.isOwner || Session.shared.can("finance") }

    func load() async {
        async let f: Void = loadFee()
        async let h: Void = loadHandovers()
        _ = await (f, h)
    }

    func loadFee() async {
        do {
            fee = try await API.shared.courierFeeSettings()
            feeError = nil
        } catch is CancellationError {
        } catch {
            feeError = error.localizedDescription
        }
    }

    func loadHandovers() async {
        do {
            handovers = try await API.shared.courierHandovers()
            handoversLoaded = true
            handoversError = nil
        } catch is CancellationError {
        } catch {
            handoversError = error.localizedDescription
        }
    }

    func saveFee(_ text: String) async {
        guard !busy else { return }
        error = nil; notice = nil
        guard let v = Money.strict(text) else {
            error = "Ставка за заказ: укажите число (0 — если не платите за заказ)"
            return
        }
        busy = true; defer { busy = false }
        do {
            fee = try await API.shared.saveCourierFee(v)
            notice = "Ставка сохранена"
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// true — отмечено (список курьеров надо перечитать).
    func settleTips(_ c: Courier) async -> Bool {
        guard !busy else { return false }
        error = nil; notice = nil
        busy = true; defer { busy = false }
        do {
            let ack = try await API.shared.settleCourierTips(courierId: c.id, expected: c.tipsOwed)
            notice = "Выплата отмечена: \(Money.rub(ack.amount ?? c.tipsOwed ?? 0))"
            return true
        } catch let e as APIDetailedError where e.code == "amount_changed" {
            // Сумма изменилась, пока окно было открыто: не выплачиваем вслепую — экран перечитает и спросит заново.
            tipsAmountChanged = true
            return true
        } catch {
            self.error = error.localizedDescription
            return true   // 409 «долг уже отмечен» — список тоже обновить
        }
    }

    /// true — заявка закрыта (долг курьера изменился — перечитать курьеров).
    func confirmHandover(_ h: CourierHandover, takenText: String) async -> Bool {
        guard !busy else { return false }
        error = nil; notice = nil
        let trimmed = takenText.trimmingCharacters(in: .whitespaces)
        var taken: Decimal? = nil
        if !trimmed.isEmpty {
            guard let v = Money.strict(trimmed), v > 0 else {
                error = "Укажите сумму числом, например 1500 или 1499,50"
                return false
            }
            taken = v
        }
        busy = true; defer { busy = false }
        do {
            _ = try await API.shared.confirmCourierHandover(id: h.id, taken: taken)
            notice = "Наличные приняты"
            await loadHandovers()
            return true
        } catch {
            self.error = error.localizedDescription
            await loadHandovers()
            return false
        }
    }

    func rejectHandover(_ h: CourierHandover, note: String) async {
        guard !busy else { return }
        error = nil; notice = nil
        let n = note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else {
            error = "Укажите причину — курьер должен понять, что исправить"
            return
        }
        busy = true; defer { busy = false }
        do {
            try await API.shared.rejectCourierHandover(id: h.id, note: String(n.prefix(255)))
            notice = "Заявка отклонена"
        } catch {
            self.error = error.localizedDescription
        }
        await loadHandovers()
    }
}

/// «Ставка за заказ» — строка в разделе «Курьеры». Окна ввода — в CourierMoneyAlerts (на весь список:
/// модификатор на Section List раздал бы каждой строке).
struct CourierFeeSection: View {
    @ObservedObject var money: CourierMoneyModel

    var body: some View {
        Section {
            if let e = money.feeError {
                Button { Task { await money.loadFee() } } label: {
                    Text("Ставка не загрузилась: \(e) · Повторить").font(.footnote).foregroundColor(Brand.red)
                }
            } else if let f = money.fee {
                if f.available == false {
                    Text("Настройка ставки недоступна").font(.footnote).foregroundColor(Brand.muted)
                } else {
                    HStack {
                        Text("Ставка за доставленный заказ").foregroundColor(Brand.text)
                        Spacer()
                        Text(Money.rub(f.feePerOrder ?? 0)).font(.subheadline.weight(.semibold)).foregroundColor(Brand.text)
                        if money.canEditFee {
                            Button("Изменить") {
                                money.feeText = ReceiptMath.moneyInput(f.feePerOrder ?? 0)
                                money.editingFee = true
                            }
                            .buttonStyle(.borderless)
                            .disabled(money.busy)
                        }
                    }
                }
            } else {
                HStack { Spacer(); ProgressView(); Spacer() }
            }
        } header: {
            Text("Ставка за заказ")
        } footer: {
            Text("Начисляется курьеру за каждый доставленный заказ. Меняет владелец или сотрудник с правом «Финансы».")
        }
        .listRowBackground(Brand.card)
    }
}

/// «Сдача наличных» — заявки курьеров, ждущие приёма.
struct CourierHandoversSection: View {
    @ObservedObject var money: CourierMoneyModel

    var body: some View {
        Section {
            if let e = money.handoversError {
                Button { Task { await money.loadHandovers() } } label: {
                    Text("Заявки не загрузились: \(e) · Повторить").font(.footnote).foregroundColor(Brand.red)
                }
            } else if !money.handoversLoaded {
                HStack { Spacer(); ProgressView(); Spacer() }
            } else if money.handovers.isEmpty {
                Text("Заявок на сдачу наличных нет").font(.footnote).foregroundColor(Brand.muted)
            } else {
                ForEach(money.handovers) { h in
                    row(h)
                }
            }
        } header: {
            Text("Сдача наличных")
        }
        .listRowBackground(Brand.card)
    }

    private func row(_ h: CourierHandover) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("\(h.courier ?? "Курьер") · \(Money.rub(h.amountDeclared ?? 0)) · заказов: \(h.ordersCount)")
                .font(.subheadline.weight(.medium)).foregroundColor(Brand.text)
            if let at = h.createdAt, !at.isEmpty {
                Text(DateFmt.short(at)).font(.caption).foregroundColor(Brand.muted)
            }
            HStack(spacing: 16) {
                Button("Принять") {
                    money.takenText = ReceiptMath.moneyInput(h.amountDeclared ?? 0)
                    money.accepting = h
                }
                .foregroundColor(Brand.green)
                Button("Отклонить") {
                    money.noteText = ""
                    money.rejecting = h
                }
                .foregroundColor(Brand.red)
            }
            .font(.caption.weight(.semibold))
            .buttonStyle(.borderless)
            .disabled(money.busy)
        }
        .padding(.vertical, 2)
    }
}

/// Окна ставки и приёма/отклонения наличных — вешаются на весь список «Курьеров».
struct CourierMoneyAlerts: ViewModifier {
    @ObservedObject var money: CourierMoneyModel
    /// Заявка закрыта — долг курьера поменялся: перечитать курьеров.
    var onChanged: () -> Void = {}

    func body(content: Content) -> some View {
        content
            .alert("Ставка за заказ", isPresented: $money.editingFee) {
                TextField("Ставка за доставленный заказ, ₽", text: $money.feeText)
                    .keyboardType(.decimalPad)
                Button("Сохранить") { Task { await money.saveFee(money.feeText) } }
                Button("Отмена", role: .cancel) {}
            } message: {
                Text("Сколько вы платите курьеру за доставленный заказ, ₽")
            }
            .alert("Принять наличные?", isPresented: Binding(
                get: { money.accepting != nil },
                set: { if !$0 { money.accepting = nil } }
            ), presenting: money.accepting) { h in
                TextField("Сколько сдал, ₽", text: $money.takenText)
                    .keyboardType(.decimalPad)
                Button("Принять") { accept(h) }
                Button("Отмена", role: .cancel) { money.accepting = nil }
            } message: { h in
                Text("\(h.courier ?? "Курьер") заявил \(Money.rub(h.amountDeclared ?? 0)). Укажите, сколько он сдал на самом деле.")
            }
            .alert("Отклонить сдачу наличных?", isPresented: Binding(
                get: { money.rejecting != nil },
                set: { if !$0 { money.rejecting = nil } }
            ), presenting: money.rejecting) { h in
                TextField("Причина", text: $money.noteText)
                Button("Отклонить", role: .destructive) { reject(h) }
                Button("Отмена", role: .cancel) { money.rejecting = nil }
            } message: { _ in
                Text("Долг курьера останется — он сможет подать новую заявку. Причину увидит курьер.")
            }
    }

    private func accept(_ h: CourierHandover) {
        money.accepting = nil
        let text = money.takenText
        let done = onChanged
        Task { @MainActor in
            if await money.confirmHandover(h, takenText: text) { done() }
        }
    }

    private func reject(_ h: CourierHandover) {
        money.rejecting = nil
        let text = money.noteText
        Task { @MainActor in await money.rejectHandover(h, note: text) }
    }
}
