import SwiftUI

// ============================================================================
//  Курьеры — routes/seller_couriers.php (пути /api/v1/seller/couriers, но
//  конверт обычный {ok,data}): GET список, POST создать (телефон = логин
//  в клиентское приложение), PUT правка (имя/пароль/права),
//  POST /{id}/block (unblock=1 — разблокировать), DELETE — отвязать от магазина.
//  Права — deny-by-default, каталог courierPermLabels() зеркалится в CourierPerms.
// ============================================================================

@MainActor
final class CouriersViewModel: ObservableObject {
    @Published var couriers: [Courier] = []
    @Published var state: LoadState = .idle
    @Published var error: String?
    @Published var createdLogin: String?
    /// created=false: у номера уже был аккаунт — курьер входит СВОИМ паролем,
    /// введённый здесь не применился. Раньше экран всё равно просил «передать
    /// курьеру логин и пароль», и курьер не мог войти с этим паролем.
    @Published var createdNotice: String?

    func load() async {
        if couriers.isEmpty { state = .loading }
        do {
            couriers = try await API.shared.couriers()
            state = .loaded
        } catch is CancellationError {
            if state == .loading { state = .idle }   // отмена: спиннер не должен висеть
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    func create(name: String, phone: String, password: String, permissions: [String]) async -> Bool {
        error = nil
        do {
            let ack = try await API.shared.createCourier(name: name, phone: phone,
                                                         password: password, permissions: permissions)
            createdLogin = ack.login ?? ack.phone
            createdNotice = ack.created == false
                ? ((ack.notice?.isEmpty == false) ? ack.notice
                   : "У этого номера уже есть аккаунт: курьер входит своим прежним паролем, введённый пароль не применён.")
                : nil
            await load()
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    func update(id: Int, name: String?, password: String?, permissions: [String]?) async -> Bool {
        error = nil
        do {
            let nameSkipped = try await API.shared.updateCourier(id: id, name: name, password: password,
                                                                 permissions: permissions)
            await load()
            // Сервер молча не меняет имя чужого аккаунта (name_skipped) — раньше
            // экран закрывался как будто всё сохранено, а имя оставалось прежним.
            if nameSkipped {
                // А116: имя от сотрудника (не владельца) сервер тоже не сохраняет.
                error = Session.shared.isOwner
                    ? "Права сохранены, но имя не изменено: курьер входит своим аккаунтом Yumurta — имя меняет он сам."
                    : "Права сохранены. Имя может менять только владелец."
            }
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    func toggleBlock(_ c: Courier) async {
        error = nil
        do {
            _ = try await API.shared.setCourierBlocked(id: c.id, unblock: c.status == "blocked")
            await load()
        } catch {
            self.error = error.localizedDescription
        }
    }

    func remove(_ c: Courier) async {
        error = nil
        do {
            try await API.shared.deleteCourier(id: c.id)
            await load()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct CouriersView: View {
    @StateObject private var vm = CouriersViewModel()
    @State private var editing: CourierEditTarget?
    /// паритет с Android: блокировка (курьер посреди доставки) и отвязка — только после вопроса.
    @State private var confirmBlock: Courier?
    @State private var confirmRemove: Courier?
    /// Круг Б: деньги курьеров — ставка, чаевые, сдача наличных.
    @StateObject private var money = CourierMoneyModel()
    @State private var confirmTips: Courier?
    /// Круг Д: сумма чаевых изменилась, пока экран был открыт — говорим об этом в окне выплаты.
    @State private var tipsNote = ""
    @State private var tipsChecking = false

    var body: some View {
        List {
            if let err = vm.error {
                Section { Text(err).font(.footnote).foregroundColor(Brand.red) }
                    .listRowBackground(Brand.card)
            }
            if let err = money.error {
                Section { Text(err).font(.footnote).foregroundColor(Brand.red) }
                    .listRowBackground(Brand.card)
            } else if let note = money.notice {
                Section { Text(note).font(.footnote).foregroundColor(Brand.green) }
                    .listRowBackground(Brand.card)
            }
            if let login = vm.createdLogin {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Курьер создан").font(.subheadline.weight(.semibold)).foregroundColor(Brand.green)
                        if let notice = vm.createdNotice {
                            Text("Логин для клиентского приложения: \(login). " + notice)
                                .font(.caption).foregroundColor(Brand.amber)
                        } else {
                            Text("Логин для клиентского приложения: \(login). Передайте курьеру логин и пароль.")
                                .font(.caption).foregroundColor(Brand.muted)
                        }
                    }
                }
                .listRowBackground(Brand.card)
            }
            ForEach(vm.couriers) { c in
                Button {
                    editing = CourierEditTarget(courier: c)
                } label: {
                    HStack {
                        Image(systemName: "figure.outdoor.cycle")
                            .foregroundColor(c.status == "blocked" ? Brand.muted : Brand.accent)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(c.name ?? "—")
                                .font(.subheadline.weight(.medium))
                                .foregroundColor(Brand.text)
                            Text(c.phone ?? "")
                                .font(.caption).foregroundColor(Brand.muted)
                            // Круг Б: заработок за сегодня по ставке магазина и долг по чаевым.
                            if let n = c.ordersToday {
                                Text("Сегодня: \(n) \(ImpLogic.plural(n, "заказ", "заказа", "заказов")) · \(Money.rub(c.earnedToday ?? 0))")
                                    .font(.caption).foregroundColor(Brand.muted)
                            }
                            if let t = c.tipsOwed, t > 0 {
                                Text("Долг по чаевым: \(Money.rub(t))")
                                    .font(.caption.weight(.semibold)).foregroundColor(Brand.amber)
                            }
                        }
                        Spacer()
                        if let n = c.activeOrders, n > 0 {
                            StatusBadge(text: "в пути: \(n)", color: .blue)
                        }
                        if c.status == "blocked" {
                            StatusBadge(text: "заблокирован", color: Brand.red)
                        }
                    }
                }
                .listRowBackground(Brand.card)
                // Без полного свайпа: длинный жест сразу удалял без вопроса
                // (сотрудник с PIN кассы, курьер, роль) — теперь только кнопкой.
                .swipeActions(allowsFullSwipe: false) {
                    Button(role: .destructive) {
                        confirmRemove = c
                    } label: {
                        Label("Отвязать", systemImage: "trash")
                    }
                    // паритет с Android: курьера со своим аккаунтом Yumurta (account_owned = false)
                    // сервер блокировать не даёт — 409 (seller_couriers.php). Кнопку не показываем.
                    if c.accountOwned != false {
                        Button {
                            if c.status == "blocked" { Task { await vm.toggleBlock(c) } }
                            else { confirmBlock = c }
                        } label: {
                            Label(c.status == "blocked" ? "Разблокировать" : "Блокировать",
                                  systemImage: c.status == "blocked" ? "lock.open" : "lock")
                        }
                        .tint(Brand.amber)
                    }
                    if let t = c.tipsOwed, t > 0 {
                        Button { askSettle(c) } label: {
                            Label("Выплатить чаевые", systemImage: "banknote")
                        }
                        .tint(Brand.green)
                    }
                }
                .contextMenu {
                    if let t = c.tipsOwed, t > 0 {
                        Button { askSettle(c) } label: { Label("Выплатить чаевые", systemImage: "banknote") }
                    }
                }
                .accessibilityAction(named: "Выплатить чаевые") {
                    if let t = c.tipsOwed, t > 0 { askSettle(c) }
                }
            }
            // Круг Б: ставка за заказ и заявки на сдачу наличных (как в кабинете).
            CourierFeeSection(money: money)
            CourierHandoversSection(money: money)
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Brand.bg.ignoresSafeArea())
        .navigationTitle("Курьеры")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button { editing = CourierEditTarget(courier: nil) } label: { Image(systemName: "plus") }
            }
        }
        .refreshable {
            await vm.load()
            await money.load()
        }
        .modifier(CourierMoneyAlerts(money: money, onChanged: { Task { await vm.load() } }))
        .alert("Отметить выплату чаевых?", isPresented: Binding(
            get: { confirmTips != nil },
            set: { if !$0 { confirmTips = nil } }
        ), presenting: confirmTips) { c in
            Button("Отмена", role: .cancel) { confirmTips = nil }
            Button("Выплатил") { settle(c) }
        } message: { c in
            Text("\(tipsNote)\(c.name ?? "Курьер") получает \(Money.rub(c.tipsOwed ?? 0)) чаевых. Отметка закроет долг по чаевым за доставленные заказы.")
        }
        .listState(vm.state, isEmpty: vm.couriers.isEmpty,
                   emptyIcon: "figure.outdoor.cycle", emptyTitle: "Курьеров нет",
                   emptySubtitle: "Курьер входит в клиентское приложение по телефону и паролю",
                   retry: { Task { await vm.load() } },
                   emptyActionTitle: "Добавить курьера",
                   emptyAction: { editing = CourierEditTarget(courier: nil) })
        .sheet(item: $editing) { target in
            CourierEditSheet(vm: vm, courier: target.courier)
        }
        .alert("Заблокировать курьера?", isPresented: Binding(
            get: { confirmBlock != nil },
            set: { if !$0 { confirmBlock = nil } }
        ), presenting: confirmBlock) { c in
            Button("Отмена", role: .cancel) { confirmBlock = nil }
            Button("Заблокировать", role: .destructive) {
                confirmBlock = nil
                Task { await vm.toggleBlock(c) }
            }
        } message: { c in
            Text(blockMessage(c))
        }
        .alert("Отвязать курьера?", isPresented: Binding(
            get: { confirmRemove != nil },
            set: { if !$0 { confirmRemove = nil } }
        ), presenting: confirmRemove) { c in
            Button("Отмена", role: .cancel) { confirmRemove = nil }
            Button("Отвязать", role: .destructive) {
                confirmRemove = nil
                Task { await vm.remove(c) }
            }
        } message: { c in
            Text("\(c.name ?? "Курьер") больше не сможет брать заказы этого заведения.")
        }
        .task { await vm.load() }
        .task { await money.load() }
    }

    /// Перед окном выплаты перечитываем курьеров: сервер закрывает долг на момент запроса,
    /// а на экране могла висеть старая сумма (за день добавились чаевые или касса уже выдала часть).
    private func askSettle(_ c: Courier) {
        guard !tipsChecking else { return }
        tipsChecking = true
        Task { @MainActor in
            defer { tipsChecking = false }
            let before = c.tipsOwed ?? 0
            guard let fresh = try? await API.shared.couriers(),
                  let cur = fresh.first(where: { $0.id == c.id }) else {
                vm.error = "Не удалось обновить сумму чаевых — проверьте интернет и повторите"
                return
            }
            vm.error = nil
            vm.couriers = fresh
            let now = cur.tipsOwed ?? 0
            if now <= 0 {
                vm.error = "Долг по чаевым уже закрыт — выплачивать нечего"
                return
            }
            if now != before {
                let was = Money.rub(before)
                let nowText = Money.rub(now)
                tipsNote = "Сумма изменилась: было \(was), сейчас \(nowText). "
            } else {
                tipsNote = ""
            }
            confirmTips = cur
        }
    }

    private func settle(_ c: Courier) {
        confirmTips = nil
        Task { @MainActor in
            if await money.settleTips(c) { await vm.load() }
            // Круг И: 409 amount_changed — показываем новую сумму и спрашиваем заново.
            if money.tipsAmountChanged {
                money.tipsAmountChanged = false
                askSettle(c)
            }
        }
    }

    private func blockMessage(_ c: Courier) -> String {
        let n = c.activeOrders ?? 0
        let tail = n > 0 ? " Сейчас у него заказов в работе: \(n)." : ""
        return "\(c.name ?? "Курьер") не сможет войти и брать заказы, пока его не разблокируют." + tail
    }
}

struct CourierEditTarget: Identifiable {
    let id = UUID()
    let courier: Courier?
}

struct CourierEditSheet: View {
    @ObservedObject var vm: CouriersViewModel
    let courier: Courier?
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var phone = ""
    @State private var password = ""
    @State private var perms: Set<String> = Set(CourierPerms.defaults)
    @State private var isSubmitting = false
    @State private var localError: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("Курьер") {
                    // паритет с Android: имя и пароль чужого аккаунта меняет только сам курьер.
                    if foreign {
                        Text("Курьер входит своим аккаунтом Yumurta — имя и пароль меняет только он сам. Здесь можно поменять права.")
                            .font(.caption).foregroundColor(Brand.muted)
                    } else if notOwner {
                        // А116: имя и пароль существующего курьера меняет только владелец (403 / name_skipped).
                        Text("Имя может менять только владелец. Пароль курьера меняет только владелец организации. Здесь можно поменять права.")
                            .font(.caption).foregroundColor(Brand.muted)
                    }
                    TextField("Имя *", text: $name)
                        .disabled(foreign || notOwner)
                    if courier == nil {
                        TextField("Телефон (логин) *", text: $phone.phoneInput).keyboardType(.phonePad)
                    } else {
                        LabeledContent("Телефон", value: courier?.phone ?? "—")
                    }
                    // Сервер требует от 6 символов (seller_couriers.php: «Минимум 6 символов»),
                    // а приложение пускало 4–5 и получало отказ после нажатия.
                    if !foreign && !notOwner {
                        SecureField(courier == nil ? "Пароль (мин. 6 символов, если у номера ещё нет аккаунта Yumurta) *" : "Новый пароль (не менять — пусто)",
                                    text: $password)
                            .textContentType(.newPassword)
                    }
                }
                Section("Права в приложении") {
                    ForEach(CourierPerms.all, id: \.self) { code in
                        Toggle(CourierPerms.label(code), isOn: Binding(
                            get: { perms.contains(code) },
                            set: { on in if on { perms.insert(code) } else { perms.remove(code) } }
                        ))
                        .tint(Brand.green)
                    }
                }
                if let err = localError {
                    Section { Text(err).font(.footnote).foregroundColor(Brand.red) }
                }
                Section {
                    Button {
                        Task { await submit() }
                    } label: {
                        HStack { Spacer(); if isSubmitting { ProgressView() } else { Text("Сохранить").bold() }; Spacer() }
                    }
                    .disabled(isSubmitting || !isValid)
                } footer: {
                    // Подсказки «мин. 6 символов» пропадают, как только начали ввод, —
                    // серая «Сохранить» выглядела сломанной. Пишем, чего не хватает.
                    if let why = invalidReason { Text(why) }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Brand.bg.ignoresSafeArea())
            .navigationTitle(courier == nil ? "Новый курьер" : "Курьер")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) { Button("Отмена") { dismiss() } }
            }
            .onAppear {
                if let c = courier {
                    name = c.name ?? ""
                    perms = Set(c.permissions ?? CourierPerms.defaults)
                }
            }
        }
    }

    /// Курьер со своим аккаунтом Yumurta (сервер: account_owned = false).
    private var foreign: Bool { courier?.accountOwned == false }
    /// Сотрудник (не владелец) правит существующего курьера: только права (А116).
    private var notOwner: Bool { courier != nil && !Session.shared.isOwner }

    private var isValid: Bool {
        if foreign || notOwner { return true }   // правим только права
        let n = !name.trimmingCharacters(in: .whitespaces).isEmpty
        if courier == nil {
            return n && !phone.trimmingCharacters(in: .whitespaces).isEmpty && password.count >= 6
        }
        return n && (password.isEmpty || password.count >= 6)
    }

    /// Причина серой «Сохранить» — те же условия, что в isValid.
    private var invalidReason: String? {
        if foreign || notOwner { return nil }
        if name.trimmingCharacters(in: .whitespaces).isEmpty { return "Укажите имя курьера" }
        if courier == nil && phone.trimmingCharacters(in: .whitespaces).isEmpty { return "Укажите телефон — это логин курьера" }
        if courier == nil && password.count < 6 { return "Пароль — мин. 6 символов (если у номера ещё нет аккаунта Yumurta)" }
        if courier != nil && !password.isEmpty && password.count < 6 { return "Новый пароль — минимум 6 символов" }
        return nil
    }

    @MainActor private func submit() async {
        guard !isSubmitting else { return }   // двойной тап создавал двух курьеров
        // Телефон — это логин курьера в приложении. Опечатка (пропущенная цифра)
        // создавала аккаунт, в который курьер потом не мог войти.
        if courier == nil {
            let digitCount = phone.filter { $0.isASCII && $0.isNumber }.count
            if !(10...15).contains(digitCount) {
                localError = "Телефон — 10–11 цифр, например +7 900 123-45-67"
                return
            }
        }
        isSubmitting = true
        localError = nil
        let ok: Bool
        if let c = courier {
            // Имя шлём, только если его правили: иначе у чужого аккаунта сервер
            // на каждое сохранение прав отвечал бы «имя не изменено».
            let newName = name.trimmingCharacters(in: .whitespaces)
            // Чужому аккаунту имя и пароль не шлём: сервер их не меняет (пароль — 422).
            // Сотрудник (не владелец) — тоже: имя сервер не сохранит, пароль — 403 (А116).
            let foreignAcc = c.accountOwned == false || !Session.shared.isOwner
            ok = await vm.update(id: c.id, name: (foreignAcc || newName == (c.name ?? "")) ? nil : name,
                                 password: (foreignAcc || password.isEmpty) ? nil : password,
                                 permissions: Array(perms) + [CourierPerms.listMarker])
        } else {
            ok = await vm.create(name: name.trimmingCharacters(in: .whitespaces),
                                 phone: phone.trimmingCharacters(in: .whitespaces),
                                 password: password, permissions: Array(perms) + [CourierPerms.listMarker])
        }
        isSubmitting = false
        if ok { dismiss() } else { localError = vm.error }
    }
}
