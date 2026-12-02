import SwiftUI

// ============================================================================
//  Стоп-лист — GET/POST/DELETE /api/seller/stop-list.
//  Постановка на стоп (товар целиком) с причиной и таймером until_minutes,
//  снятие — DELETE (сервер сам возвращает доступность позиции).
// ============================================================================

/// Волна 27: монотонные часы, которые идут и пока телефон заблокирован (systemUptime в сне стоит —
/// после блокировки остаток «осталось N мин» оказывался больше настоящего). Часы телефона не участвуют.
enum StopClock {
    static func now() -> TimeInterval {
        TimeInterval(clock_gettime_nsec_np(CLOCK_MONOTONIC)) / 1_000_000_000
    }
}

@MainActor
final class StopListViewModel: ObservableObject {
    @Published var items: [StopListItem] = []
    @Published var state: LoadState = .idle
    @Published var error: String?

    // Добавление
    @Published var products: [ProductSummary] = []
    @Published var searching = false
    /// Поиск товара не удался (нет сети). Раньше список просто пустел, и
    /// казалось, что такого товара нет — блюдо так и не ставили на стоп.
    @Published var searchError: String?
    /// АY (сайт А616): сервер знает «До закрытия» (until_close) — признак: until_in_sec
    /// у строк стоп-листа или новые поля у товаров в поиске. Нет признака — как раньше.
    @Published private(set) var knowsUntilClose = false
    /// Когда прочитан список (время работы устройства, не часы): остаток срока —
    /// until_in_sec сервера минус прошедшее с загрузки, часы телефона не участвуют.
    private(set) var loadedUptime = StopClock.now()

    func load() async {
        if items.isEmpty { state = .loading }
        do {
            let payload = try await API.shared.stopList()
            items = payload.items
            loadedUptime = StopClock.now()
            // Непустой список без until_in_sec — сервер старый (или сайт откатили).
            if !payload.items.isEmpty { knowsUntilClose = payload.knowsUntilClose }
            state = .loaded
        } catch is CancellationError {
            if state == .loading { state = .idle }   // отмена: спиннер не должен висеть
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    /// Последний введённый запрос: поздний ответ на «мол» не должен затирать «молоко».
    private var lastQuery = ""

    func searchProducts(_ q: String) async {
        lastQuery = q
        searching = true
        var found: [ProductSummary] = []
        var failure: String?
        do {
            let page = try await API.shared.products(category: nil, status: nil, q: q, page: 1)
            found = page.items
            if !page.items.isEmpty { knowsUntilClose = page.knowsFilters }
        } catch is CancellationError {
        } catch {
            failure = error.localizedDescription
        }
        guard q == lastQuery else { return }
        products = found
        searchError = failure
        searching = false
    }

    /// Поиск с задержкой: раньше каждая буква слала запрос всего каталога
    /// (на «молоко» — шесть подряд), и на слабой сети ответы шли в очередь.
    private var searchTask: Task<Void, Never>?
    func scheduleSearch(_ q: String) {
        searchTask?.cancel()
        lastQuery = q          // ответ на прежний текст уже не применится
        searching = true
        searchTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled else { return }
            await self?.searchProducts(q)
        }
    }

    private var adding = false

    /// «осталось 2 ч 5 мин» по until_in_sec сервера; nil — поля нет (старый сервер) или без срока.
    func remainingText(_ item: StopListItem) -> String? {
        guard let sec = item.untilInSec else { return nil }
        let elapsed = max(0, StopClock.now() - loadedUptime)
        let left = Double(sec) - elapsed
        // Сервер снимает истёкшие стопы при чтении списка — здесь только подсказка.
        guard left > 0 else { return "срок вышел, обновите список" }
        let minutes = max(1, Int((left / 60).rounded(.up)))
        if minutes < 60 { return "осталось \(minutes) мин" }
        let h = minutes / 60, m = minutes % 60
        return m == 0 ? "осталось \(h) ч" : "осталось \(h) ч \(m) мин"
    }

    // ── Стоп по добавке (нет сиропа, нет сыра): сервер принимает modifier_id в POST /stop-list ──
    /// Добавки выбранного товара (группы с вариантами); modsFor — для какого товара список.
    @Published private(set) var mods: [ModifierGroup] = []
    @Published private(set) var modsFor: Int?
    @Published private(set) var modsLoading = false

    /// Добавки товара. Сбой — список пуст: стоп всего товара работает как раньше.
    func loadMods(productId: Int?) async {
        modsFor = productId
        mods = []
        guard let pid = productId else { modsLoading = false; return }
        modsLoading = true
        let groups = (try? await API.shared.productModifiers(productId: pid)) ?? []
        guard modsFor == pid else { return }   // успели выбрать другой товар
        mods = groups.filter { !($0.options ?? []).isEmpty }
        modsLoading = false
    }

    func addToStop(productId: Int, reason: String?, untilMinutes: Int?, untilClose: Bool = false,
                   modifierId: Int? = nil) async -> Bool {
        // Двойной тап «Поставить на стоп» — второй запрос получал ошибку.
        guard !adding else { return false }
        adding = true
        defer { adding = false }
        error = nil
        do {
            _ = try await API.shared.addToStopList(productId: productId, modifierId: modifierId,
                                                   reason: reason, untilMinutes: untilMinutes,
                                                   untilClose: untilClose && knowsUntilClose)
            await load()
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    /// Позиции, снятие которых уже в пути: повторный свайп «Вернуть» слал
    /// второй DELETE, и поверх успешного снятия появлялась ошибка «не найдено».
    private var removingIds: Set<Int> = []

    func remove(_ item: StopListItem) async {
        guard !removingIds.contains(item.itemId) else { return }
        removingIds.insert(item.itemId)
        defer { removingIds.remove(item.itemId) }
        error = nil
        do {
            try await API.shared.removeFromStopList(id: item.itemId)
            items.removeAll { $0.itemId == item.itemId }
        } catch is CancellationError {
        } catch {
            // 404 «не найдена» — стоп уже сняли (станция, касса, истёк срок), или ответ потерялся.
            // Перечитываем список: позиции там нет — цель достигнута, ошибку не показываем
            // (раньше строка висела, и повтор снова давал «не найдена»).
            let msg = error.localizedDescription
            if let payload = try? await API.shared.stopList() {
                items = payload.items
                loadedUptime = StopClock.now()
                if payload.items.contains(where: { $0.itemId == item.itemId }) { self.error = msg }
            } else {
                self.error = msg
            }
        }
    }
}

struct StopListView: View {
    @StateObject private var vm = StopListViewModel()
    @State private var showAdd = false
    /// Круг Б: счётчики порций (station_hall.php) и окно «Осталось порций…».
    @StateObject private var portions = StopPortionsModel()
    @State private var portionSheet: PortionSheetTarget?

    var body: some View {
        List {
            if let err = vm.error {
                Section { Text(err).font(.footnote).foregroundColor(Brand.red) }
            }
            StopPortionsSection(model: portions) { t in portionSheet = PortionSheetTarget(preset: t) }
            ForEach(vm.items) { item in
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.modifierName ?? item.productName ?? "Позиция")
                        .font(.subheadline.weight(.medium))
                        .foregroundColor(Brand.text)
                    if item.modifierId != nil, let pname = item.productName {
                        Text("Модификатор товара «\(pname)»").font(.caption).foregroundColor(Brand.muted)
                    }
                    // паритет с Android: кто поставил на стоп (by_name сервера).
                    if let who = item.byName, !who.isEmpty {
                        Text("поставил: " + who).font(.caption).foregroundColor(Brand.muted)
                    }
                    HStack(spacing: 8) {
                        if let reason = item.reason, !reason.isEmpty {
                            Text(reason).font(.caption).foregroundColor(Brand.muted)
                        }
                        if let until = (item.untilTs ?? "").isEmpty ? item.until : item.untilTs, !until.isEmpty {
                            StatusBadge(text: "до \(DateFmt.short(until))", color: Brand.amber)
                        }
                        // АY: остаток — по часам сервера (until_in_sec), а не телефона.
                        if item.untilInSec != nil {
                            // Пересчёт раз в минуту.
                            TimelineView(.periodic(from: .now, by: 60)) { _ in
                                if let left = vm.remainingText(item) {
                                    Text(left).font(.caption2).foregroundColor(Brand.amber)
                                }
                            }
                        }
                        Spacer()
                        Text(DateFmt.short(item.createdAt)).font(.caption2).foregroundColor(Brand.muted)
                    }
                }
                .listRowBackground(Brand.card)
                .swipeActions(edge: .trailing) {
                    Button {
                        Task { await vm.remove(item) }
                    } label: {
                        Label("Вернуть", systemImage: "arrow.uturn.backward")
                    }
                    .tint(Brand.green)
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Brand.bg.ignoresSafeArea())
        .navigationTitle("Стоп-лист")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Button { showAdd = true } label: { Label("Поставить на стоп", systemImage: "nosign") }
                    Button { portionSheet = PortionSheetTarget(preset: nil) } label: {
                        Label("Осталось порций…", systemImage: "number")
                    }
                } label: { Image(systemName: "plus") }
                .accessibilityLabel("Добавить")
            }
        }
        .refreshable {
            await vm.load()
            await portions.load()
        }
        .listState(vm.state, isEmpty: vm.items.isEmpty && portions.items.isEmpty,
                   emptyIcon: "nosign", emptyTitle: "Стоп-лист пуст",
                   emptySubtitle: "Все позиции в продаже",
                   retry: { Task { await vm.load() } })
        .sheet(isPresented: $showAdd) {
            AddToStopSheet(vm: vm)
                .errorAlert($vm.error)
        }
        .sheet(item: $portionSheet) { t in
            PortionCounterSheet(stopVM: vm, model: portions, preset: t.preset)
        }
        .task { await vm.load() }
        .task { await portions.load() }
    }
}

/// Лист «Осталось порций…»: preset — строка счётчика; nil — выбрать блюдо поиском.
struct PortionSheetTarget: Identifiable {
    let id = UUID()
    let preset: PortionEditTarget?
}

struct AddToStopSheet: View {
    @ObservedObject var vm: StopListViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var selected: ProductSummary?
    @State private var reason = ""
    @State private var duration = 0   // минуты; 0 = бессрочно
    /// Код последнего скана: пока он стоит в поле — единственное точное совпадение выбираем само.
    /// Ручной ввод сбрасывает (автовыбор только на результат именно скана).
    @State private var scannedCode: String?
    /// Поиск по отсканированному коду закончился пустой выдачей.
    @State private var scanMiss = false
    /// Стоп по добавке: nil — весь товар (как раньше).
    @State private var modifierId: Int?

    private func applyScanned(_ code: String) {
        scannedCode = code
        scanMiss = false
        if query.trimmingCharacters(in: .whitespaces) == code {
            // Тот же код уже в поле — onChange не сработает, ищем сразу.
            Task { await vm.searchProducts(code) }
        } else {
            query = code
        }
    }

    /// Поиск закончился: если это ответ на скан (в поле всё ещё его код) — выбираем единственное точное совпадение.
    /// Устаревший ответ сюда не доходит: VM не снимает «searching» для прежнего запроса.
    private func scanSearchFinished() {
        guard let code = scannedCode,
              query.trimmingCharacters(in: .whitespaces) == code,
              vm.searchError == nil else { return }
        if let i = BarcodeLogic.exactMatch(code: code, barcodes: vm.products.map { $0.barcode }) {
            scannedCode = nil
            selected = vm.products[i]
        } else {
            scanMiss = vm.products.isEmpty
        }
    }

    // «До завтра» раньше было ровно 1440 минут: блюдо, снятое в 22:00, не
    // продавалось и весь следующий день до 22:00. Теперь «До конца дня» —
    // до полуночи по Москве (время сервера), а сутки — отдельным пунктом.
    private let baseDurations: [(Int, String)] = [
        (0, "Бессрочно"), (60, "1 час"), (180, "3 часа"), (-1, "До конца дня"), (1440, "Сутки"),
    ]
    /// АY: «До закрытия» (-2) — until_close, по часам работы на сервере (сайт А616).
    private var durations: [(Int, String)] {
        guard vm.knowsUntilClose else { return baseDurations }
        var d = baseDurations
        d.insert((-2, "До закрытия"), at: 3)
        return d
    }

    /// Минут до ближайшей полуночи по поясу заведения (ShopTime.current; без города — Москва), не меньше 1.
    private static func minutesToMoscowMidnight(_ now: Date = Date()) -> Int {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = ShopTime.current
        let next = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: now)) ?? now.addingTimeInterval(86_400)
        return max(1, Int((next.timeIntervalSince(now) / 60).rounded(.up)))
    }

    private func loadMods(_ pid: Int?) {
        Task { @MainActor in await vm.loadMods(productId: pid) }
    }

    /// «Поставить на стоп». Добавка — только из списка текущего товара (после смены товара выбор сброшен).
    private func submit() {
        guard let p = selected else { return }
        let pid = p.productId
        var mod: Int?
        if let m = modifierId, vm.modsFor == pid,
           vm.mods.contains(where: { g in (g.options ?? []).contains(where: { $0.optionId == m }) }) {
            mod = m
        }
        // «До закрытия» без признака сервера не выбрать; на всякий случай
        // без него уходит «До конца дня», а не бессрочный стоп.
        let minutes: Int? = duration < 0 ? Self.minutesToMoscowMidnight() : (duration > 0 ? duration : nil)
        let why: String? = reason.isEmpty ? nil : reason
        let close = duration == -2
        Task { @MainActor in
            if await vm.addToStop(productId: pid, reason: why, untilMinutes: minutes,
                                  untilClose: close, modifierId: mod) {
                dismiss()
            }
        }
    }

    /// Что ставим на стоп: весь товар или одну добавку (блюдо остаётся в продаже без неё).
    @ViewBuilder
    private var modifiersSection: some View {
        if let p = selected, vm.modsFor == p.productId, !vm.mods.isEmpty {
            Section {
                modifierRow(title: "Весь товар", id: nil, available: true)
                ForEach(vm.mods) { g in
                    ForEach(g.options ?? []) { o in
                        modifierRow(title: [o.name ?? "—", g.name ?? ""].filter { !$0.isEmpty }.joined(separator: " · "),
                                    id: o.optionId, available: o.isAvailable ?? true)
                    }
                }
            } header: {
                Text("Что ставим на стоп")
            } footer: {
                if modifierId != nil {
                    Text("Блюдо останется в продаже — без этой добавки.")
                }
            }
        } else if selected != nil && vm.modsLoading {
            Section { Text("Проверяем добавки…").font(.footnote).foregroundColor(Brand.muted) }
        }
    }

    private func modifierRow(title: String, id: Int?, available: Bool) -> some View {
        Button {
            modifierId = id
        } label: {
            HStack {
                Text(title).foregroundColor(Brand.text)
                if !available {
                    Text("уже не в продаже").font(.caption).foregroundColor(Brand.muted)
                }
                Spacer()
                if modifierId == id {
                    Image(systemName: "checkmark").foregroundColor(Brand.accent)
                }
            }
        }
        .accessibilityAddTraits(modifierId == id ? .isSelected : [])
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Товар") {
                    HStack {
                        TextField("Поиск товара", text: $query)
                            .onChange(of: query) { q in
                                if let c = scannedCode, q.trimmingCharacters(in: .whitespaces) != c {
                                    scannedCode = nil
                                    scanMiss = false
                                }
                                vm.scheduleSearch(q)   // с задержкой, не на каждую букву
                            }
                        BarcodeScanButton { result in applyScanned(result.value) }
                    }
                    if scanMiss {
                        Text(BarcodeLogic.notFoundNote)
                            .font(.footnote).foregroundColor(Brand.muted)
                    }
                    if vm.searching { ProgressView() }
                    if let err = vm.searchError, !vm.searching {
                        Button { Task { await vm.searchProducts(query) } } label: {
                            Text("Не удалось найти: \(err) · Повторить")
                                .font(.footnote).foregroundColor(Brand.red)
                        }
                    }
                    ForEach(vm.products.prefix(8)) { p in
                        Button {
                            selected = p
                        } label: {
                            HStack {
                                Text(p.name ?? "—").foregroundColor(Brand.text)
                                Spacer()
                                if selected?.productId == p.productId {
                                    Image(systemName: "checkmark").foregroundColor(Brand.accent)
                                }
                            }
                        }
                    }
                }
                modifiersSection
                Section("Параметры") {
                    TextField("Причина (необязательно)", text: $reason)
                    Picker("Срок", selection: $duration) {
                        ForEach(durations, id: \.0) { value, label in
                            Text(label).tag(value)
                        }
                    }
                }
                Section {
                    Button {
                        submit()
                    } label: {
                        HStack { Spacer(); Text("Поставить на стоп").bold(); Spacer() }
                    }
                    .disabled(selected == nil)
                } footer: {
                    // Кнопка серая, пока товар не отмечен галочкой, — без подсказки
                    // казалось, что «Поставить на стоп» не работает.
                    if selected == nil {
                        Text("Выберите товар в списке выше — нажмите на его название.")
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Brand.bg.ignoresSafeArea())
            .navigationTitle("На стоп")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Отмена") { dismiss() }
                }
            }
            .onChange(of: vm.searching) { busy in
                if !busy { scanSearchFinished() }
            }
            .onChange(of: selected?.productId) { pid in
                modifierId = nil
                loadMods(pid)
            }
            .task { await vm.searchProducts("") }
        }
    }
}
