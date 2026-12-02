import SwiftUI

// ============================================================================
//  Лояльность / кешбэк — GET /api/seller/loyalty (loyalty_programs или дефолт
//  {cashback_percent:0, …, is_active:0}), сохранение POST /api/seller/loyalty.
// ============================================================================

@MainActor
final class LoyaltyViewModel: ObservableObject {
    @Published var state: LoadState = .idle
    @Published var error: String?
    @Published var success = false
    @Published var saving = false
    /// К-57: последний ответ сервера (режим, лимит списания, QR-правило, ограничения).
    @Published var program: LoyaltyProgram?
    @Published var limitText = ""

    // Правка после сохранения снимает «Сохранено»: надпись висела над
    // уже изменёнными и ещё не сохранёнными полями.
    @Published var isActive = false { didSet { success = false } }
    @Published var cashbackText = "" { didSet { success = false } }
    @Published var minOrderText = "" { didSet { success = false } }
    @Published var expireDaysText = "" { didSet { success = false } }

    func load() async {
        state = .loading
        do {
            let lp = try await API.shared.loyalty()
            isActive = lp.isActive ?? false
            cashbackText = lp.cashbackPercent.map { "\($0)" } ?? "0"
            minOrderText = lp.minOrderForCashback.map { "\($0)" } ?? "0"
            expireDaysText = lp.pointsExpireDays.map(String.init) ?? ""
            program = lp
            limitText = lp.pointsRedeemMaxPercent.map { "\($0)" } ?? ""
            state = .loaded
        } catch is CancellationError {
            if state == .loading { state = .idle }   // отмена: спиннер не должен висеть
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    /// К-57: PUT только изменённых полей; ответ {saved:true} — перечитываем GET (без сброса
    /// несохранённых правок четырёх старых полей). 422 — текст сервера.
    func patch(_ fields: [String: Any?]) async {
        guard state == .loaded, !saving else { return }
        saving = true
        defer { saving = false }
        error = nil
        success = false
        do {
            try await API.shared.patchLoyalty(fields)
            success = true
        } catch {
            self.error = error.localizedDescription
        }
        // Успех или отказ — на экране то, что на сервере (переключатель не врёт).
        if let lp = try? await API.shared.loyalty() {
            program = lp
            limitText = lp.pointsRedeemMaxPercent.map { "\($0)" } ?? ""
        }
    }

    func saveLimit() async {
        let raw = limitText.trimmingCharacters(in: .whitespaces)
        guard let v = Money.strict(raw), v >= 0, v <= 100 else {
            error = "Лимит списания — число от 0 до 100"
            return
        }
        await patch(["points_redeem_max_percent": "\(v)"])
    }

    func save() async {
        // Настройки не прочитаны (идёт загрузка или она упала) — в полях пусто,
        // и «Сохранить» выключало программу и обнуляло кешбэк на сервере.
        // Двойной тап — один запрос.
        guard state == .loaded, !saving else { return }
        saving = true
        defer { saving = false }
        error = nil
        success = false
        // Строгий разбор: «1 000» раньше давало 1 ₽, а «30 » в сроке — «бессрочно».
        let cbRaw = cashbackText.trimmingCharacters(in: .whitespaces)
        let moRaw = minOrderText.trimmingCharacters(in: .whitespaces)
        let edRaw = expireDaysText.filter { !$0.isWhitespace }
        // «Кешбэк» — как в подписях формы выше (было «Кэшбэк» только здесь).
        guard cbRaw.isEmpty || Money.strict(cbRaw) != nil else { error = "Кешбэк — число, например 5"; return }
        guard moRaw.isEmpty || Money.strict(moRaw) != nil else { error = "Минимальный заказ — число, например 500"; return }
        guard edRaw.isEmpty || Int(edRaw) != nil else { error = "Срок жизни баллов — целое число дней"; return }
        do {
            try await API.shared.saveLoyalty(
                cashbackPercent: cbRaw.isEmpty ? 0 : (Money.strict(cbRaw) ?? 0),
                minOrder: moRaw.isEmpty ? 0 : (Money.strict(moRaw) ?? 0),
                expireDays: Int(edRaw),
                isActive: isActive
            )
            success = true
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct LoyaltyView: View {
    @StateObject private var vm = LoyaltyViewModel()
    /// Круг Б: покупки клиентов без кешбэка (А5452).
    @StateObject private var missed = LoyaltyMissedModel()
    /// А116: сохранение (POST /api/seller/loyalty) — право «Начислять бонусы»
    /// (StaffAccess::actionPerms → customers.bonus), иначе 403. Без права — просмотр.
    private var canEdit: Bool { Session.shared.can("customers.bonus") }

    var body: some View {
        Form {
            // Заголовок строкой и footer вместе SwiftUI не принимает:
            // инициализатора Section(_:content:footer:) не существует.
            // Поэтому заголовок тоже отдельным замыканием.
            Section {
                Toggle("Программа включена", isOn: $vm.isActive).tint(Brand.green)
                HStack {
                    Text("Кешбэк, %")
                    Spacer()
                    TextField("0", text: $vm.cashbackText)
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 90)
                }
                HStack {
                    Text("Мин. заказ, ₽")
                    Spacer()
                    TextField("0", text: $vm.minOrderText)
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 90)
                }
                HStack {
                    Text("Баллы сгорают через, дн.")
                    Spacer()
                    TextField("∞", text: $vm.expireDaysText)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 90)
                }
            } header: {
                Text("Кешбэк баллами")
            } footer: {
                Text(canEdit
                     ? "Баллы начисляются автоматически при выполнении заказа (1 балл = 1 ₽)."
                     : "Баллы начисляются автоматически при выполнении заказа (1 балл = 1 ₽).\nПроцент кешбэка и условия программы меняет владелец или сотрудник с правом «Начислять и списывать бонусы».")
            }
            .disabled(!canEdit)

            modeSection

            LoyaltyMissedSection(model: missed)

            Section {
                Button("Сохранить") { Task { await vm.save() } }
                    .font(.subheadline.weight(.bold))
                    .frame(maxWidth: .infinity)
                    .foregroundColor(Brand.accent)
                    .disabled(vm.state != .loaded || vm.saving || !canEdit)
                if vm.success {
                    Text("Сохранено").font(.footnote).foregroundColor(Brand.green)
                }
                if let err = vm.error {
                    Text(err).font(.footnote).foregroundColor(Brand.red)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Brand.bg.ignoresSafeArea())
        .navigationTitle("Лояльность")
        .navigationBarTitleDisplayMode(.inline)
        .listState(vm.state, isEmpty: vm.state != .loaded,
                   emptyIcon: "heart", emptyTitle: "Загрузка…",
                   retry: { Task { await vm.load() } })
        // Один раз (или после ошибки): возврат на вкладку затирал правки.
        .task { if vm.state != .loaded { await vm.load() } }
        .task { await missed.load() }
        // Программу включили / поменяли процент — что можно начислить, считаем заново.
        .onChange(of: vm.success) { ok in if ok { Task { await missed.load() } } }
    }

    // ── К-57: режим программы, списание только по QR, лимит, табак ───────────
    /// Старый сервер ничего из этого не шлёт — секции нет.
    @ViewBuilder
    private var modeSection: some View {
        if let p = vm.program,
           p.mode != nil || p.cardSpendVerifiedOnly != nil || p.pointsRedeemMaxPercent != nil
            || (p.systemRestrictedCount ?? 0) > 0 {
            Section {
                if let mode = p.mode {
                    Text(mode == "discount" ? "Режим: скидка \(p.cashbackPercent ?? 0) %" : "Режим: кешбэк баллами")
                        .font(.subheadline.weight(.semibold))
                    Picker("Режим", selection: Binding(
                        get: { mode == "discount" ? "discount" : "cashback" },
                        set: { new in
                            guard new != mode else { return }
                            Task { await vm.patch(["mode": new]) }
                        }
                    )) {
                        Text("Кешбэк").tag("cashback")
                        Text("Скидка").tag("discount")
                    }
                    .pickerStyle(.segmented)
                    Text("Проценты по категориям и исключения — в кабинете на сайте")
                        .font(.footnote).foregroundColor(Brand.muted)
                }
                if let on = p.cardSpendVerifiedOnly {
                    Toggle("Списывать баллы только по одноразовому QR", isOn: Binding(
                        get: { on },
                        set: { new in Task { await vm.patch(["card_spend_verified_only": new]) } }
                    )).tint(Brand.green)
                }
                if p.pointsRedeemMaxPercent != nil {
                    HStack {
                        Text("Лимит списания, %")
                        Spacer()
                        TextField("0", text: $vm.limitText)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 90)
                    }
                    if let eff = p.pointsRedeemMaxPercentEffective {
                        Text("Действует сейчас: \(eff) %").font(.footnote).foregroundColor(Brand.muted)
                    }
                    Button("Сохранить лимит") { Task { await vm.saveLimit() } }
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(Brand.accent)
                }
                Text("Табак и никотин: без скидок и баллов (по закону)")
                    .font(.footnote).foregroundColor(Brand.muted)
                if let n = p.systemRestrictedCount, n > 0 {
                    Text("Исключено системой: \(n)").font(.footnote).foregroundColor(Brand.muted)
                }
            }
            .disabled(!canEdit || vm.saving)
        }
    }
}

// ── Круг Б (А5452): покупки клиентов без кешбэка ─────────────────────────────
// GET /api/seller/loyalty/missed-cashback, POST /api/seller/loyalty/award-missed — как в кабинете
// (seller-settings.js): «N покупок клиентов за 30 дней без кешбэка» и «Начислить по этим покупкам».

@MainActor
final class LoyaltyMissedModel: ObservableObject {
    @Published var summary: MissedCashbackSummary?
    @Published var busy = false
    @Published var message: String?
    @Published var error: String?

    func load() async {
        // Ошибку загрузки не показываем: блок — подсказка, без него экран работает как раньше.
        if let s = try? await API.shared.missedCashback() { summary = s }
    }

    func award() async {
        guard !busy else { return }
        busy = true; defer { busy = false }
        error = nil
        do {
            let r = try await API.shared.awardMissedCashback()
            message = "Начислено: \(r.awarded ?? 0) на сумму \(Money.rub(r.sum ?? 0))"
        } catch {
            self.error = error.localizedDescription
        }
        await load()
    }
}

struct LoyaltyMissedSection: View {
    @ObservedObject var model: LoyaltyMissedModel
    @State private var confirm = false

    var body: some View {
        if let d = model.summary, (d.blocked ?? 0) + (d.fixable ?? 0) > 0 || model.message != nil {
            Section {
                content(d)
            }
            .listRowBackground(Brand.card)
        }
    }

    private func content(_ d: MissedCashbackSummary) -> some View {
        let blocked = d.blocked ?? 0, fix = d.fixable ?? 0, days = d.days ?? 30
        let total = blocked + fix
        var why: [String] = []
        if d.reasonCount("no_program") > 0 { why.append("программы нет") }
        if d.reasonCount("program_off") > 0 { why.append("программа выключена") }
        if d.reasonCount("zero_rate") > 0 { why.append("кешбэк 0 %") }
        if d.reasonCount("mode_discount") > 0 { why.append("режим «Скидка»") }
        let whyText = why.isEmpty ? "" : ": " + why.joined(separator: " / ")
        let head = "\(total) \(ImpLogic.plural(total, "покупка", "покупки", "покупок")) клиентов за \(days) дней без кешбэка\(whyText)."
        let fixWord = ImpLogic.plural(fix, "покупке", "покупкам", "покупкам")
        return VStack(alignment: .leading, spacing: 6) {
            if total > 0 {
                Text(head).font(.subheadline.weight(.semibold)).foregroundColor(Brand.amber)
            }
            if fix > 0 {
                Text("Сейчас можно начислить по \(fix) \(fixWord) на сумму \(Money.rub(d.fixableSum ?? 0)).")
                    .font(.footnote).foregroundColor(Brand.text)
                if Session.shared.can("customers.bonus") {
                    Button {
                        confirm = true
                    } label: {
                        HStack {
                            Text("Начислить по этим покупкам").font(.subheadline.weight(.semibold))
                            if model.busy { ProgressView() }
                        }
                    }
                    .buttonStyle(.borderless)
                    .disabled(model.busy)
                }
            } else if total > 0 {
                Text("Включите программу и задайте процент — после этого здесь появится кнопка «Начислить по этим покупкам». Автоматически задним числом кешбэк не начисляется.")
                    .font(.footnote).foregroundColor(Brand.muted)
            }
            if let m = model.message { Text(m).font(.footnote).foregroundColor(Brand.green) }
            if let e = model.error { Text(e).font(.footnote).foregroundColor(Brand.red) }
        }
        .alert("Начислить кешбэк по \(fix) \(fixWord)?", isPresented: $confirm) {
            Button("Начислить") { Task { await model.award() } }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Клиенты получат бонусы на сумму \(Money.rub(d.fixableSum ?? 0)) за покупки последних \(days) дней. Действие записывается в журнал.")
        }
    }
}
