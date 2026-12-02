import SwiftUI

// ============================================================================
//  Промокоды — GET /api/seller/promos (promo_codes.*), создание POST (code,
//  type percent|fixed|free_delivery, value, min_order, max_uses, expires_at),
//  удаление DELETE /api/seller/promos/{id}. Круг Д: PUT — включить/выключить (is_active),
//  изменить (value, min_order, max_uses, expires_at) и «раз на человека» (per_client_limit).
// ============================================================================

@MainActor
final class PromoCodesViewModel: ObservableObject {
    @Published var items: [PromoCode] = []
    @Published var state: LoadState = .idle
    @Published var error: String?
    /// Пояснение после действия (не ошибка).
    @Published var notice: String?

    func load() async {
        if items.isEmpty { state = .loading }
        do {
            items = try await API.shared.promoCodes()
            state = .loaded
        } catch is CancellationError {
            if state == .loading { state = .idle }   // отмена: спиннер не должен висеть
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    /// Срок кода: выбранные в пикере часы — часы заведения; уходит ISO-8601 с явным смещением
    /// (сервер переводит в МСК, где и проверяет `expires_at > NOW()`).
    static func stamp(_ d: Date) -> String {
        DateFmt.stampShop(d)
    }

    /// Включить / выключить код (PUT is_active). Выключение сервер разрешает с правом promotions.delete.
    func setActive(_ promo: PromoCode, active: Bool) async {
        error = nil
        notice = nil
        do {
            try await API.shared.updatePromoCode(id: promo.promoId, fields: ["is_active": active ? 1 : 0])
            await load()
        } catch {
            let msg = error.localizedDescription
            await load()
            self.error = msg
        }
    }

    /// Правка: уходят только изменённые поля (иначе, например, неизменный «исчерпанный» лимит
    /// потребовал бы права на удаление). Очистка поля — 0 или "".
    func update(_ promo: PromoCode, fields: [String: Any?]) async -> Bool {
        error = nil
        notice = nil
        if fields.isEmpty { return true }
        do {
            try await API.shared.updatePromoCode(id: promo.promoId, fields: fields)
            await load()
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    func create(code: String, type: String, value: Decimal, minOrder: Decimal,
                maxUses: Int?, expiresAt: Date?, perClientLimit: Int? = nil) async -> Bool {
        error = nil
        var expires: String?
        if let d = expiresAt {
            expires = Self.stamp(d)
        }
        // Снимок до запроса: без загруженного списка или если такой код уже был,
        // после обрыва связи «код на месте» не значит «создали мы».
        let listKnown = state == .loaded
        let existed = items.contains { ($0.code ?? "").uppercased() == code.uppercased() }
        do {
            _ = try await API.shared.createPromoCode(code: code, type: type, value: value,
                                                     minOrder: minOrder, maxUses: maxUses,
                                                     expiresAt: expires, perClientLimit: perClientLimit)
            await load()
            return true
        } catch {
            let msg = error.localizedDescription
            // Обрыв связи или таймаут: код мог уже создаться. Раньше окно
            // оставалось с ошибкой, повтор отвечал «такой код уже есть», а в
            // списке кода не было до обновления. Перечитываем: код на месте —
            // создан, окно закрываем.
            var dropped = false
            if let e = error as? APIError {
                switch e {
                case .network, .timeout: dropped = true
                default: break
                }
            }
            if dropped && listKnown && !existed {
                await load()
                if state == .loaded,
                   items.contains(where: { ($0.code ?? "").uppercased() == code.uppercased() }) {
                    return true
                }
            }
            self.error = msg
            return false
        }
    }

    /// Удаление этого кода уже в пути. Строка висит до ответа, её смахивали
    /// второй раз — второй DELETE получал 404, и над удачным удалением
    /// всплывала ошибка «Не найдено». Второе нажатие теперь пропускаем.
    private var deletingIds: Set<Int> = []

    func delete(_ promo: PromoCode) async {
        guard !deletingIds.contains(promo.promoId) else { return }
        deletingIds.insert(promo.promoId)
        defer { deletingIds.remove(promo.promoId) }
        error = nil
        notice = nil
        do {
            try await API.shared.deletePromoCode(id: promo.promoId)
            // Кодом уже пользовались — сервер его не удаляет, а выключает
            // (seller_settings.php, DELETE promos/{id}: used_count > 0): на него
            // ссылаются заказы. Раньше код пропадал из списка и возвращался
            // после обновления — казалось, что удаление не сработало.
            if (promo.usedCount ?? 0) > 0 {
                notice = "Код «\(promo.code ?? "")» уже применяли в заказах — он выключен, а не удалён, история сохранена"
                await load()
            } else {
                items.removeAll { $0.promoId == promo.promoId }
            }
        } catch {
            // Код уже удалили (сайт, другой телефон) или связь оборвалась после
            // удаления: перечитываем, иначе он висел в списке, и каждое
            // «Удалить» давало ту же ошибку.
            let msg = error.localizedDescription
            await load()
            self.error = msg
        }
    }
}

/// Одно окно на экран: два .sheet на одной вью не работают.
private enum PromoSheet: Identifiable {
    case create
    case edit(PromoCode)
    var id: String {
        switch self {
        case .create: return "create"
        case .edit(let p): return "edit-\(p.promoId)"
        }
    }
}

struct PromoCodesView: View {
    @StateObject private var vm = PromoCodesViewModel()
    @State private var sheet: PromoSheet?
    /// Паритет с Android: удаление промокода — только после вопроса (раньше
    /// кнопка в свайпе удаляла код, уже розданный клиентам, сразу).
    @State private var deleteTarget: PromoCode?

    var body: some View {
        List {
            if let err = vm.error {
                Text(err).font(.footnote).foregroundColor(Brand.red)
                    .listRowBackground(Brand.card)
            }
            if let note = vm.notice {
                Text(note).font(.footnote).foregroundColor(Brand.amber)
                    .listRowBackground(Brand.card)
            }
            ForEach(vm.items) { promo in
                Button { vm.error = nil; sheet = .edit(promo) } label: {
                    PromoCodeRow(promo: promo)
                }
                .buttonStyle(.plain)
                .listRowBackground(Brand.card)
                    // Без полного свайпа: длинный жест удалял промокод, который
                    // уже раздали клиентам, без вопроса — только кнопкой.
                    .swipeActions(allowsFullSwipe: false) {
                        // Круг Д: включить код можно всем, выключить — с правом promotions.delete (как на сервере).
                        if promo.isActive != true {
                            Button { Task { await vm.setActive(promo, active: true) } } label: {
                                Label("Включить", systemImage: "power")
                            }
                            .tint(Brand.green)
                        } else if Session.shared.can("promotions.delete") {
                            Button { Task { await vm.setActive(promo, active: false) } } label: {
                                Label("Выключить", systemImage: "pause.circle")
                            }
                            .tint(Brand.amber)
                        }
                        // Удаление промокода — то же право, что архивация акции.
                        if Session.shared.can("promotions.delete") {
                            Button(role: .destructive) {
                                deleteTarget = promo
                            } label: {
                                Label("Удалить", systemImage: "trash")
                            }
                        }
                    }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Brand.bg.ignoresSafeArea())
        .refreshable { await vm.load() }
        .listState(vm.state, isEmpty: vm.items.isEmpty,
                   emptyIcon: "ticket", emptyTitle: "Промокодов нет",
                   emptySubtitle: "Создайте код на скидку или бесплатную доставку",
                   retry: { Task { await vm.load() } },
                   emptyActionTitle: "Создать промокод",
                   emptyAction: { vm.error = nil; sheet = .create })
        .navigationTitle("Промокоды")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                // Ошибка прошлого удаления не должна всплывать в новом окне создания.
                Button { vm.error = nil; sheet = .create } label: { Image(systemName: "plus") }
            }
        }
        .confirmationDialog(
            "Удалить промокод?",
            isPresented: Binding(get: { deleteTarget != nil }, set: { if !$0 { deleteTarget = nil } }),
            titleVisibility: .visible,
            presenting: deleteTarget
        ) { promo in
            Button("Удалить «\(promo.code ?? "промокод")»", role: .destructive) {
                let p = promo
                deleteTarget = nil
                Task { await vm.delete(p) }
            }
            Button("Отмена", role: .cancel) { deleteTarget = nil }
        } message: { promo in
            Text((promo.usedCount ?? 0) > 0
                 ? "Кодом уже пользовались — он не удалится, а будет выключен (включить можно снова), история заказов сохранится."
                 : "Код перестанет действовать для клиентов.")
        }
        .sheet(item: $sheet) { item in
            switch item {
            case .create: PromoCodeCreateSheet(vm: vm, editing: nil)
            case .edit(let p): PromoCodeCreateSheet(vm: vm, editing: p)
            }
        }
        .task { await vm.load() }
    }
}

struct PromoCodeRow: View {
    let promo: PromoCode

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(promo.code ?? "—")
                    .font(.subheadline.weight(.bold))
                    .foregroundColor(Brand.text)
                Spacer()
                StatusBadge(text: valueLabel, color: Brand.accent)
            }
            HStack(spacing: 8) {
                if let min = promo.minOrder, min > 0 { Text("от \(Money.rub(min))") }
                Text(usedText)
                if let exp = promo.expiresBest, !exp.isEmpty { Text("до \(DateFmt.shortShop(exp))") }
            }
            .font(.caption)
            .foregroundColor(Brand.muted)
            Text(perClientText)
                .font(.caption2).foregroundColor(Brand.muted)
            // Статус: «Выключен» важнее «Истёк» и «Исчерпан» (как в кабинете на сайте).
            if promo.isActive != true {
                StatusBadge(text: "Выключен", color: Brand.muted)
            } else if promo.isExpired {
                StatusBadge(text: "Истёк", color: Brand.red)
            } else if promo.isExhausted {
                StatusBadge(text: "Исчерпан", color: Brand.amber)
            }
        }
        .padding(.vertical, 3)
    }

    private var perClientText: String {
        if let n = promo.perClientLimit, n > 0 { return "на клиента: \(n)" }
        return "на клиента: без ограничений"
    }

    /// «использован 2 раз» → «2 раза»; с лимитом — «2 из 10 раз», «0 из 1 раза».
    private var usedText: String {
        let n = promo.usedCount ?? 0
        if let limit = promo.maxUses {
            let one = limit % 10 == 1 && limit % 100 != 11
            return "использован \(n) из \(limit) " + (one ? "раза" : "раз")
        }
        let m100 = n % 100, m10 = n % 10
        let few = m10 >= 2 && m10 <= 4 && !(m100 >= 12 && m100 <= 14)
        return "использован \(n) " + (few ? "раза" : "раз")
    }

    private var valueLabel: String {
        switch promo.type {
        // 7,5% раньше показывалось как «−7%».
        case "percent":
            let s = NSDecimalNumber(decimal: promo.value ?? 0).stringValue.replacingOccurrences(of: ".", with: ",")
            return "−" + s + "%"
        case "fixed": return "−\(Money.rub(promo.value))"
        case "free_delivery": return "Бесплатная доставка"
        default: return promo.type ?? "—"
        }
    }
}

private struct PromoCodeCreateSheet: View {
    @ObservedObject var vm: PromoCodesViewModel
    /// nil — новый код; иначе правка существующего (сам код менять нельзя).
    let editing: PromoCode?
    @Environment(\.dismiss) private var dismiss
    @State private var perClientText = ""
    @State private var seeded = false
    @State private var code = ""
    @State private var type = "percent"
    @State private var valueText = ""
    @State private var minOrderText = ""
    @State private var maxUsesText = ""
    @State private var hasExpiry = false
    @State private var expiresAt = PromoCodeCreateSheet.defaultExpiry()   // конец дня через 30 суток, часы заведения
    @State private var sending = false
    /// Срок по умолчанию: конец дня 23:59 через 30 суток по часам заведения (паритет с Android).
    private static func defaultExpiry() -> Date {
        let w = DateFmt.shopWall(Date().addingTimeInterval(30 * 86400))
        return Calendar.current.date(bySettingHour: 23, minute: 59, second: 0, of: w) ?? w
    }

    /// Скидка 0 (или 0 %) давала «рабочий» код без скидки, процент больше 100 —
    /// «−150%». У бесплатной доставки суммы нет.
    private var valueOK: Bool {
        if type == "free_delivery" { return true }
        guard let v = Money.strict(valueText), v > 0 else { return false }
        return type != "percent" || v <= 100
    }
    /// Лимит «0» создавал код, который нельзя применить ни разу. Пусто — без лимита.
    private var maxUsesOK: Bool {
        let t = maxUsesText.filter { !$0.isWhitespace }
        return t.isEmpty || (Int(t).map { $0 > 0 } ?? false)
    }
    /// «Раз на человека»: пусто — без ограничения; иначе 1…1000 (предел сервера).
    private var perClientOK: Bool {
        let t = perClientText.filter { !$0.isWhitespace }
        return t.isEmpty || (Int(t).map { $0 > 0 && $0 <= 1000 } ?? false)
    }

    /// Почему «Создать» серая. Раньше кнопка гасла молча (скидка 150 %, лимит 0,
    /// «1,5,0» в сумме) — казалось, что она не работает. Пустые поля не ругаем.
    private var blockReason: String? {
        // Предел сервера (А1137): код — не длиннее 50 символов.
        if code.trimmingCharacters(in: .whitespaces).unicodeScalars.count > 50 { return "Код — не длиннее 50 символов" }
        let value = valueText.trimmingCharacters(in: .whitespaces)
        if type != "free_delivery" && !value.isEmpty && !valueOK {
            return type == "percent" ? "Скидка — число больше 0 и не больше 100 %" : "Скидка — число больше 0, например 300"
        }
        let minOrder = minOrderText.trimmingCharacters(in: .whitespaces)
        if !minOrder.isEmpty && Money.strict(minOrderText) == nil {
            return "Мин. сумма заказа — число, например 500"
        }
        if !maxUsesOK { return "Макс. использований — целое число больше 0 или пусто" }
        if !perClientOK { return "На одного клиента — целое число от 1 до 1000 или пусто" }
        return nil
    }

    /// Правка: поля — из выбранного кода (один раз).
    private func seed() {
        guard !seeded, let p = editing else { return }
        seeded = true
        code = p.code ?? ""
        type = p.type ?? "percent"
        if type != "free_delivery", let v = p.value { valueText = NSDecimalNumber(decimal: v).stringValue }
        if let m = p.minOrder, m > 0 { minOrderText = NSDecimalNumber(decimal: m).stringValue }
        if let u = p.maxUses, u > 0 { maxUsesText = String(u) }
        if let c = p.perClientLimit, c > 0 { perClientText = String(c) }
        if let e = p.expiresBest, !e.isEmpty, let d = DateFmt.parse(e) {
            hasExpiry = true
            expiresAt = DateFmt.shopWall(d)
        }
    }

    /// Только изменённые поля; очистка — 0 / "" (nil клиент из тела выбрасывает).
    private func saveEdit(_ promo: PromoCode) {
        var fields: [String: Any?] = [:]
        let newType = type
        let typeChanged = newType != (promo.type ?? "percent")
        if typeChanged { fields["type"] = newType }
        let newValue: Decimal = newType == "free_delivery" ? 0 : (Money.strict(valueText) ?? 0)
        if newValue != (promo.value ?? 0) || typeChanged { fields["value"] = "\(newValue)" }
        let newMin = Money.strict(minOrderText) ?? 0
        if newMin != (promo.minOrder ?? 0) { fields["min_order"] = "\(newMin)" }
        let newMax = Int(maxUsesText.filter { !$0.isWhitespace }) ?? 0
        if newMax != (promo.maxUses ?? 0) { fields["max_uses"] = newMax }
        let newPer = Int(perClientText.filter { !$0.isWhitespace }) ?? 0
        if newPer != (promo.perClientLimit ?? 0) { fields["per_client_limit"] = newPer }
        let oldDate: Date? = (promo.expiresBest ?? "").isEmpty ? nil : DateFmt.parse(promo.expiresBest).map { DateFmt.shopWall($0) }
        let newDate: Date? = hasExpiry ? expiresAt : nil
        var dateChanged = (oldDate == nil) != (newDate == nil)
        if let o = oldDate, let nd = newDate, abs(o.timeIntervalSince(nd)) >= 60 { dateChanged = true }
        if dateChanged { fields["expires_at"] = newDate.map { PromoCodesViewModel.stamp($0) } ?? "" }
        Task { @MainActor in
            let ok = await vm.update(promo, fields: fields)
            sending = false
            if ok { dismiss() }
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Промокод") {
                    TextField("Код (например, SALE20)", text: $code)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .disabled(editing != nil)
                    Picker("Тип", selection: $type) {
                        Text("Процент").tag("percent")
                        Text("Фиксированная сумма").tag("fixed")
                        Text("Бесплатная доставка").tag("free_delivery")
                    }
                    if type != "free_delivery" {
                        TextField(type == "percent" ? "Скидка, %" : "Скидка, ₽", text: $valueText)
                            .keyboardType(.decimalPad)
                    }
                    TextField("Мин. сумма заказа, ₽ (0 = любая)", text: $minOrderText)
                        .keyboardType(.decimalPad)
                    TextField("Макс. использований (пусто = без лимита)", text: $maxUsesText)
                        .keyboardType(.numberPad)
                    TextField("Сколько раз один клиент (1 = раз на человека, пусто = без ограничения)", text: $perClientText)
                        .keyboardType(.numberPad)
                    Toggle("Срок действия", isOn: $hasExpiry).tint(Brand.accent)
                    if hasExpiry {
                        // Прошедшая дата создавала уже просроченный код.
                        DatePicker("Действует до", selection: $expiresAt, in: (editing == nil ? DateFmt.shopWall(Date()) : Date.distantPast)...,
                                   displayedComponents: [.date, .hourAndMinute])
                    }
                }
                if let reason = blockReason {
                    Text(reason).font(.footnote).foregroundColor(Brand.amber)
                }
                if let err = vm.error {
                    Text(err).font(.footnote).foregroundColor(Brand.red)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Brand.bg.ignoresSafeArea())
            .navigationTitle(editing == nil ? "Новый промокод" : "Промокод")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear { seed() }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(sending ? "…" : (editing == nil ? "Создать" : "Сохранить")) {
                        // Флаг — до Task: второй тап в том же кадре давал «код уже есть».
                        guard !sending, valueOK, maxUsesOK, perClientOK else { return }
                        sending = true
                        if let promo = editing { saveEdit(promo); return }
                        Task {
                            let ok = await vm.create(
                                code: code.trimmingCharacters(in: .whitespaces).uppercased(),
                                type: type,
                                // Строго: «1 000» раньше давало скидку 1 ₽, а лимит
                                // «1 000» — безлимит.
                                value: type == "free_delivery" ? 0 : (Money.strict(valueText) ?? 0),
                                minOrder: Money.strict(minOrderText) ?? 0,
                                maxUses: Int(maxUsesText.filter { !$0.isWhitespace }),
                                expiresAt: hasExpiry ? expiresAt : nil,
                                perClientLimit: Int(perClientText.filter { !$0.isWhitespace })
                            )
                            sending = false
                            if ok { dismiss() }
                        }
                    }
                    .disabled(sending || code.trimmingCharacters(in: .whitespaces).isEmpty
                              // У «Бесплатной доставки» поля суммы нет — не требуем его.
                              || !valueOK
                              || (!minOrderText.trimmingCharacters(in: .whitespaces).isEmpty && Money.strict(minOrderText) == nil)
                              || !maxUsesOK || !perClientOK
                              || code.trimmingCharacters(in: .whitespaces).unicodeScalars.count > 50)
                }
            }
        }
    }
}
