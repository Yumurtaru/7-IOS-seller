import SwiftUI
import Combine

// ============================================================================
//  Листы ожидания — кто ждёт товар и кто ждёт снижения цены.
//  GET /api/seller/waitlist → {waitlist, price_alerts}. Только чтение:
//  уведомления рассылает сервер, когда товар появляется или цена падает.
// ============================================================================

@MainActor
final class WaitlistViewModel: ObservableObject {
    @Published var waiting: [WaitlistEntry] = []
    @Published var alerts: [PriceAlertEntry] = []
    @Published var state: LoadState = .idle

    var isEmpty: Bool { waiting.isEmpty && alerts.isEmpty }

    func load() async {
        if isEmpty { state = .loading }
        do {
            let res = try await API.shared.waitlist()
            waiting = res.waitlist ?? []
            alerts = res.priceAlerts ?? []
            state = .loaded
        } catch is CancellationError {
            if state == .loading { state = .idle }   // отмена: спиннер не должен висеть
        } catch {
            state = .failed(error.localizedDescription)
        }
    }
}

struct WaitlistView: View {
    @StateObject private var vm = WaitlistViewModel()

    var body: some View {
        List {
            if !vm.waiting.isEmpty {
                Section("Ждут поступления") {
                    ForEach(vm.waiting) { row in
                        HStack {
                            Text(row.name ?? "—").font(.subheadline).foregroundColor(Brand.text)
                            Spacer()
                            StatusBadge(text: "\(row.waiting ?? 0)", color: Brand.accent)
                        }
                    }
                }
                .listRowBackground(Brand.card)
            }
            if !vm.alerts.isEmpty {
                Section("Ждут снижения цены") {
                    ForEach(vm.alerts) { row in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(row.name ?? "—").font(.subheadline).foregroundColor(Brand.text)
                                Text("до \(Money.rub(row.targetPrice))")
                                    .font(.caption).foregroundColor(Brand.muted)
                            }
                            Spacer()
                            StatusBadge(text: "\(row.watchers ?? 0)", color: Brand.amber)
                        }
                    }
                }
                .listRowBackground(Brand.card)
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Brand.bg.ignoresSafeArea())
        .navigationTitle("Листы ожидания")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await vm.load() }
        // Не только .idle: ушли с экрана посреди первой загрузки — она отменилась,
        // состояние осталось .loading, и при возврате спиннер висел навсегда.
        .task { if vm.state != .loaded { await vm.load() } }
        .listState(vm.state, isEmpty: vm.isEmpty,
                   emptyIcon: "hourglass", emptyTitle: "Список пуст",
                   emptySubtitle: "Здесь появятся клиенты, которые ждут товар или снижения цены",
                   retry: { Task { await vm.load() } })
    }
}

// ============================================================================
//  Брони столов — GET /api/seller/reservations?status=&date=, смена статуса,
//  новая бронь (POST /api/seller/reservations).
//  Статусы принимает сервер: confirmed | rejected | cancelled | seated | no_show.
// ============================================================================

extension Notification.Name {
    /// Push «reservation» на открытом приложении (AppDelegate.willPresent): открытый
    /// список броней перечитывается сам.
    static let reservationPush = Notification.Name("yumurta.reservationPush")
}

/// Действие с бронью, которое ждёт подтверждения (отмена, отказ, «не пришли»).
struct ReservationPendingAction {
    let reservation: TableReservation
    let status: String   // cancelled | rejected | no_show
}

@MainActor
final class ReservationsViewModel: ObservableObject {
    @Published var items: [TableReservation] = []
    @Published var state: LoadState = .idle
    /// Номер последнего запроса: ответ на прежний фильтр/период, пришедший
    /// позже нового, раньше перетирал экран данными не того фильтра.
    private var loadGen = 0
    @Published var error: String?
    @Published var statusFilter: String? { didSet { if statusFilter != oldValue { reloadForFilter() } } }
    /// День броней. По умолчанию «Сегодня» по часам заведения: хостес работает
    /// с сегодняшними гостями, а не с последними 300 бронями за все даты.
    @Published var dayMode: DayMode = .today { didSet { if dayMode != oldValue { reloadForFilter() } } }
    @Published var pickedDay: Date = ShopTime.todayDate() {
        didSet { if dayMode == .pick && pickedDay != oldValue { reloadForFilter() } }
    }
    @Published var busyId: Int?
    /// Новых заявок (pending) на другие дни — при фильтре по дню их не видно,
    /// поэтому над списком плашка «показать».
    @Published var otherPending = 0
    /// refund_hours из настроек депозита; nil — неизвестно (нет права «Настройки»,
    /// сбой) — тогда окно отмены пишет правило словами.
    @Published var refundHours: Int?
    private var depositSettingsTried = false
    /// Круг Б: итог действия с депозитом («Ссылка скопирована», «Депозит возвращён гостю»).
    @Published var notice: String?

    /// `showAllDates` — открыли из push «Бронь стола»: бронь может быть на другой день, поэтому «Все даты».
    init(showAllDates: Bool = false) {
        if showAllDates { dayMode = .all }
    }

    enum DayMode: String, CaseIterable {
        case today, tomorrow, pick, all
        var title: String {
            switch self {
            case .today: return "Сегодня"
            case .tomorrow: return "Завтра"
            case .pick: return "Дата"
            case .all: return "Все даты"
            }
        }
    }

    // П-22.8: «ожидает» на сервере — pending (status=new отдавал пустой список);
    // добавлены «Отклонены» и «Не пришли» (rejected, no_show).
    static let chips: [(String?, String)] = [
        (nil, "Все"), ("pending", "Новые"), ("confirmed", "Подтверждены"),
        ("seated", "За столом"), ("rejected", "Отклонены"), ("cancelled", "Отменены"),
        ("no_show", "Не пришли"),
    ]

    /// Дата для ?date= (yyyy-MM-dd); nil — все даты.
    var dateQuery: String? {
        switch dayMode {
        case .today: return ShopTime.ymd()
        case .tomorrow: return ShopTime.ymd(Date().addingTimeInterval(86_400))
        case .pick: return DateFmt.ymd(pickedDay)
        case .all: return nil
        }
    }

    private func reloadForFilter() {
        items = []
        notice = nil   // плашка «Ссылка скопирована» не переезжает на другой день/фильтр
        state = .loading
        loadGen += 1
        Task { await load() }
    }

    func load() async {
        loadGen += 1
        let myGen = loadGen
        if items.isEmpty { state = .loading }
        let day = dateQuery
        do {
            let fresh = try await API.shared.reservations(status: statusFilter, date: day)
            guard myGen == loadGen else { return }
            items = fresh
            state = .loaded
        } catch is CancellationError {
            if myGen == loadGen && state == .loading { state = .idle }   // отмена: спиннер не должен висеть
            return
        } catch {
            guard myGen == loadGen else { return }
            state = .failed(error.localizedDescription)
            return
        }
        await refreshOtherPending(day: day, gen: myGen)
        if items.contains(where: { $0.depositStatus == "paid" }) { await loadDepositSettingsOnce() }
    }

    /// Новые заявки на другие дни (от сегодняшнего): без этого гость, оставивший
    /// заявку на завтра, не был виден при фильтре «Сегодня».
    private func refreshOtherPending(day: String?, gen: Int) async {
        guard let day, statusFilter == nil || statusFilter == "pending" else {
            otherPending = 0
            return
        }
        guard let all = try? await API.shared.reservations(status: "pending"), gen == loadGen else { return }
        let today = ShopTime.ymd()
        otherPending = all.filter { r in
            let d = r.date ?? ""
            return d != day && d >= today
        }.count
    }

    /// Показать все новые заявки (по плашке «ещё N на другие дни»). Два didSet подряд
    /// дают два запроса — ответ первого отбрасывает loadGen.
    func showAllPending() {
        dayMode = .all
        statusFilter = "pending"
    }

    private func loadDepositSettingsOnce() async {
        guard !depositSettingsTried else { return }
        depositSettingsTried = true
        // Раздел «Сервисный сбор и депозит» — право «Настройки»: без него сервер ответит 403.
        guard Session.shared.can("settings") else { return }
        if let s = try? await API.shared.reservationDepositSettings() { refundHours = s.refundHours }
    }

    /// После новой брони — показать её день (иначе бронь на завтра «пропадала»).
    func showDay(_ day: Date) {
        let ymd = DateFmt.ymd(day)
        if dayMode == .all || ymd == dateQuery {
            Task { await load() }
            return
        }
        if ymd == ShopTime.ymd() {
            dayMode = .today          // didSet перечитает
            return
        }
        pickedDay = day               // в режиме .pick didSet перечитает сам
        if dayMode != .pick { dayMode = .pick }   // иначе перечитает смена режима
    }

    /// Круг Б: ссылка на оплату депозита — в буфер обмена. Ссылки нет (бронь заведена
    /// «Новой бронью» с телефона) — сервер её создаёт (POST …/deposit/link).
    func copyDepositLink(_ r: TableReservation) async {
        guard busyId == nil else { return }
        error = nil; notice = nil
        if let u = r.depositUrl, !u.isEmpty {
            UIPasteboard.general.string = u
            notice = "Ссылка скопирована"
            return
        }
        busyId = r.reservationId
        defer { busyId = nil }
        do {
            let l = try await API.shared.reservationDepositLink(id: r.reservationId)
            if let u = l.url, !u.isEmpty {
                UIPasteboard.general.string = u
                notice = "Ссылка скопирована"
            } else {
                error = "Сервер не вернул ссылку — обновите список"
            }
            await load()
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Круг Б: ручной возврат депозита гостю по СБП (право «Отмена заказов», как на сервере).
    func refundDeposit(_ r: TableReservation) async {
        guard busyId == nil else { return }
        busyId = r.reservationId
        defer { busyId = nil }
        error = nil; notice = nil
        do {
            _ = try await API.shared.reservationDepositRefund(id: r.reservationId)
            notice = "Депозит возвращён гостю"
        } catch {
            self.error = error.localizedDescription
        }
        let keep = (error, notice)
        await load()
        error = keep.0; notice = keep.1
    }

    func setStatus(_ r: TableReservation, _ status: String) async {
        // Кнопка гаснет только к следующему кадру: два быстрых тапа слали два
        // запроса, второй возвращал ошибку поверх удачного действия.
        guard busyId == nil else { return }
        busyId = r.reservationId
        defer { busyId = nil }
        // Прежняя ошибка не висит красной полосой над следующим удачным действием.
        error = nil
        notice = nil
        do {
            try await API.shared.setReservationStatus(id: r.reservationId, status: status)
            await load()
        } catch {
            self.error = error.localizedDescription
            // 409/422 — бронь уже изменили (гость отменил, хостес на другом
            // устройстве) — или обрыв связи: перечитываем, иначе у брони
            // оставались кнопки прежнего статуса и каждое нажатие давало ошибку.
            let msg = self.error
            await load()
            self.error = msg
        }
    }
}

/// Тексты брони: начало по часам заведения, депозит в карточке и в окне отмены.
enum ReservationText {
    /// Начало брони по стенным часам заведения (date + time); не разобралось — nil.
    static func start(_ r: TableReservation) -> Date? {
        guard let d = r.date, d.count == 10, let t = r.time, t.count >= 5 else { return nil }
        return ShopTime.wallDate(d + " " + String(t.prefix(5)))
    }

    /// Время брони уже наступило — можно отметить «Не пришли».
    static func started(_ r: TableReservation, now: Date = Date()) -> Bool {
        guard let s = start(r) else { return false }
        return now >= s
    }

    private static func isClosed(_ r: TableReservation) -> Bool {
        ["cancelled", "rejected", "no_show"].contains(r.status ?? "")
    }

    private static func amount(_ r: TableReservation) -> Decimal {
        let paid = r.depositPaid ?? 0
        return paid > 0 ? paid : (r.depositAmount ?? 0)
    }

    /// Строка депозита в карточке; nil — депозита нет.
    static func depositLine(_ r: TableReservation) -> (text: String, color: Color)? {
        let st = r.depositStatus ?? "none"
        let sum = amount(r)
        guard st != "none", sum > 0 else { return nil }
        let money = Money.rub(sum)
        let note = r.depositNote ?? ""
        switch st {
        case "pending":
            // У закрытой брони «ждёт оплаты» ничего не значит — ссылку сервер уже отозвал.
            if isClosed(r) { return nil }
            if r.depositUrl?.isEmpty == false { return ("Депозит \(money) · ждёт оплаты", Brand.amber) }
            return ("Депозит \(money) · не оплачен", Brand.amber)
        case "paid":
            if note.hasPrefix("forfeited") {
                return ("Депозит \(money) · оплачен, остался заведению", Brand.muted)
            }
            if let back = r.depositRefunded, back > 0 {
                return ("Депозит \(money) · возвращено гостю \(Money.rub(back))", Brand.muted)
            }
            return ("Депозит \(money) · оплачен", Brand.green)
        case "applied":
            return ("Депозит \(money) · засчитан в чек", Brand.green)
        case "refunded":
            return ("Депозит \(money) · возвращён гостю", Brand.muted)
        default:
            return ("Депозит \(money)", Brand.muted)
        }
    }

    /// Что будет с депозитом при отмене/отказе/«не пришли» — как решает сервер
    /// (Deposit::onCancel): отказ заведения — возврат всегда; «не пришли» — остаётся
    /// заведению; отмена — возврат, если до брони не меньше refund_hours.
    static func depositOnClose(_ r: TableReservation, status: String, refundHours: Int?) -> String? {
        let st = r.depositStatus ?? "none"
        let sum = amount(r)
        guard st != "none", sum > 0 else { return nil }
        let money = Money.rub(sum)
        switch st {
        case "pending":
            if r.depositUrl?.isEmpty == false { return "Ссылка на оплату депозита перестанет действовать." }
            return nil
        case "applied":
            return "Депозит \(money) уже засчитан в чек — сам он гостю не вернётся."
        case "paid":
            if (r.depositNote ?? "").hasPrefix("forfeited") { return "Депозит \(money) остаётся заведению." }
            if status == "rejected" { return "Депозит \(money) вернётся гостю по СБП." }
            if status == "no_show" { return "Депозит \(money) останется заведению." }
            guard let h = refundHours else {
                return "Депозит \(money) вернётся гостю, если до брони осталось не меньше срока возврата из настроек депозита; иначе останется заведению."
            }
            guard let s = start(r) else {
                return "Депозит \(money) вернётся гостю, если до брони не меньше \(h) ч; иначе останется заведению."
            }
            let left = s.timeIntervalSinceNow / 3600
            if left >= Double(h) { return "Депозит \(money) вернётся гостю по СБП." }
            return "Депозит \(money) останется заведению: отмена позже чем за \(h) ч до брони."
        default:
            return nil
        }
    }
}

struct ReservationsView: View {
    @StateObject private var vm: ReservationsViewModel
    init(fromPush: Bool = false) {
        _vm = StateObject(wrappedValue: ReservationsViewModel(showAllDates: fromPush))
    }
    /// Паритет с Android: «Отклонить»/«Отменить»/«Не пришли» — с подтверждением.
    /// Кнопка стоит вплотную к «Подтвердить», и промах отклонял бронь гостя без возврата.
    @State private var confirmAction: ReservationPendingAction?
    @State private var showCreate = false
    /// Круг Б: «Вернуть депозит» — с вопросом (деньги уходят гостю, отменить нельзя).
    @State private var refundTarget: TableReservation?

    var body: some View {
        VStack(spacing: 0) {
            dayChips
            statusChips
            if vm.otherPending > 0 { otherPendingBar }
            if let e = vm.error { InlineErrorBar(message: e) }
            else if let n = vm.notice {
                Text(n).font(.footnote.weight(.semibold)).foregroundColor(Brand.onFill)
                    .frame(maxWidth: .infinity).padding(.vertical, 6).background(Brand.green)
            }
            List {
                ForEach(vm.items) { r in
                    reservationRow(r)
                        .padding(.vertical, 2)
                        .listRowBackground(Brand.card)
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .refreshable { await vm.load() }
            .listState(vm.state, isEmpty: vm.items.isEmpty,
                       emptyIcon: "calendar", emptyTitle: "Броней нет",
                       emptySubtitle: emptySubtitle,
                       retry: { Task { await vm.load() } })
        }
        .background(Brand.bg.ignoresSafeArea())
        .navigationTitle("Брони столов")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { showCreate = true } label: { Label("Новая бронь", systemImage: "plus") }
                    .accessibilityLabel("Новая бронь")
            }
        }
        .sheet(isPresented: $showCreate) {
            ReservationCreateSheet(onCreated: { day in vm.showDay(day) })
        }
        // Не только .idle: ушли с экрана посреди первой загрузки — она отменилась,
        // состояние осталось .loading, и при возврате спиннер висел навсегда.
        .task { if vm.state != .loaded { await vm.load() } }
        // Из фона — перечитываем: новые брони и отмены гостей за это время не
        // были видны до «потянуть вниз», и «Подтвердить» у отменённой брони
        // заканчивалось ошибкой (как уже сделано в «Записях» и «Бронях» жилья).
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
            Task { await vm.load() }
        }
        // Push «Новая бронь стола» на открытом приложении — список перечитывается сам.
        .onReceive(NotificationCenter.default.publisher(for: .reservationPush)) { _ in
            Task { await vm.load() }
        }
        .alert(refundTitle, isPresented: Binding(
            get: { refundTarget != nil },
            set: { if !$0 { refundTarget = nil } }
        ), presenting: refundTarget) { r in
            Button("Вернуть", role: .destructive) {
                refundTarget = nil
                Task { await vm.refundDeposit(r) }
            }
            Button("Отмена", role: .cancel) { refundTarget = nil }
        } message: { _ in
            Text("Деньги уйдут гостю по СБП. Отменить возврат нельзя.")
        }
        .confirmationDialog(
            Text(confirmTitle(confirmAction)),
            isPresented: Binding(get: { confirmAction != nil }, set: { if !$0 { confirmAction = nil } }),
            titleVisibility: .visible,
            presenting: confirmAction
        ) { a in
            Button(confirmButtonTitle(a.status), role: .destructive) {
                confirmAction = nil
                Task { await vm.setStatus(a.reservation, a.status) }
            }
            Button("Не менять", role: .cancel) { confirmAction = nil }
        } message: { a in
            Text(confirmMessage(a))
        }
    }

    private var emptySubtitle: String {
        switch vm.dayMode {
        case .today: return "На сегодня броней нет. Новая бронь по звонку — кнопка «+» вверху"
        case .tomorrow: return "На завтра броней нет"
        case .pick: return "На этот день броней нет"
        case .all: return "Заявки на бронь столов появятся здесь"
        }
    }

    private var dayChips: some View {
        VStack(alignment: .leading, spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(ReservationsViewModel.DayMode.allCases, id: \.self) { m in
                        FilterChip(title: m.title, selected: vm.dayMode == m) { vm.dayMode = m }
                    }
                }
                .padding(.horizontal, 16)
            }
            if vm.dayMode == .pick {
                DatePicker("День брони", selection: $vm.pickedDay, displayedComponents: .date)
                    .datePickerStyle(.compact)
                    .environment(\.locale, Locale(identifier: "ru_RU"))
                    .foregroundColor(Brand.text)
                    .padding(.horizontal, 16)
            }
        }
        .padding(.top, 10)
    }

    private var statusChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(ReservationsViewModel.chips, id: \.1) { value, title in
                    FilterChip(title: title, selected: vm.statusFilter == value) { vm.statusFilter = value }
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
        }
    }

    private var otherPendingBar: some View {
        Button { vm.showAllPending() } label: {
            HStack(spacing: 8) {
                Image(systemName: "bell.badge").foregroundColor(Brand.amber)
                Text("Новых заявок на другие дни: \(vm.otherPending) — показать")
                    .font(.footnote.weight(.semibold)).foregroundColor(Brand.text)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
            .background(Brand.card)
        }
        .buttonStyle(.plain)
        .accessibilityHint("Показать все новые заявки")
    }

    @ViewBuilder
    private func reservationRow(_ r: TableReservation) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(r.name?.isEmpty == false ? r.name! : "Без имени")
                        .font(.subheadline.weight(.semibold)).foregroundColor(Brand.text)
                    Text("\(DateFmt.day(r.date)) в \(DateFmt.time(r.time)) · гостей: \(r.guests ?? 0)")
                        .font(.caption).foregroundColor(Brand.muted)
                    if let t = r.tableNumber, !t.isEmpty {
                        Text("стол №\(t)").font(.caption2).foregroundColor(Brand.muted)
                    }
                    if let c = r.comment, !c.isEmpty {
                        Text(c).font(.caption2).foregroundColor(Brand.muted).lineLimit(2)
                    }
                    if let dep = ReservationText.depositLine(r) {
                        Label(dep.text, systemImage: "banknote")
                            .font(.caption.weight(.semibold)).foregroundColor(dep.color)
                    }
                }
                Spacer(minLength: 8)
                StatusBadge(text: ReservationLabels.label(r.status),
                            color: ReservationLabels.color(r.status))
            }
            // Телефон делаем кликабельным: бронь чаще всего надо
            // подтвердить звонком, а не кнопкой.
            if let phone = r.phone, !phone.isEmpty,
               let url = URL(string: "tel:\(phone.filter { $0.isNumber || $0 == "+" })") {
                Link(destination: url) {
                    Label(phone, systemImage: "phone").font(.caption)
                }
                // Без стиля ссылка в строке List срабатывает от тапа по всей
                // строке — касание рядом с «Подтвердить» звонило гостю.
                .buttonStyle(.borderless)
            }
            depositActions(r)
            // «Не пришли» появляется в момент начала брони сам, без перерисовки списка:
            // TimelineView пересчитывает условие раз в минуту.
            TimelineView(.everyMinute) { ctx in
                actionsRow(r, now: ctx.date)
            }
        }
    }

    private var refundTitle: String {
        guard let r = refundTarget else { return "Вернуть депозит?" }
        let paid = r.depositPaid ?? 0
        let sum = paid > 0 ? paid : (r.depositAmount ?? 0)
        return "Вернуть \(Money.rub(sum)) гостю по СБП?"
    }

    /// Круг Б: ссылка на депозит у открытой брони, ждущей оплаты; ручной возврат оплаченного.
    @ViewBuilder
    private func depositActions(_ r: TableReservation) -> some View {
        let st = r.depositStatus ?? "none"
        let open = !["cancelled", "rejected", "no_show", "seated"].contains(r.status ?? "")
        let hasUrl = !(r.depositUrl ?? "").isEmpty
        let canRefund = st == "paid" && (r.depositRefunded ?? 0) <= 0 && Session.shared.can("orders.cancel")
        if (st == "pending" && open) || canRefund {
            WrapHStack(spacing: 8) {
                if st == "pending" && open {
                    Button(hasUrl ? "Скопировать ссылку на депозит" : "Получить ссылку на депозит") {
                        Task { await vm.copyDepositLink(r) }
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.borderless)
                    .foregroundColor(Brand.accent)
                    .disabled(vm.busyId != nil)
                }
                if canRefund {
                    Button("Вернуть депозит") { refundTarget = r }
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.borderless)
                        .foregroundColor(Brand.red)
                        .disabled(vm.busyId != nil)
                }
            }
        }
    }

    @ViewBuilder
    private func actionsRow(_ r: TableReservation, now: Date) -> some View {
        // Права как на сервере (tables.php): статусы — orders.status,
        // отказ/отмена/«не пришли» — orders.cancel. Без права кнопка вела к 403.
        let canStatus = Session.shared.can("orders.status")
        let canCancel = Session.shared.can("orders.cancel")
        if (r.status == "new" || r.status == "pending" || r.status == "confirmed")
            && (canStatus || canCancel) {
            WrapHStack(spacing: 8) {
                if r.status != "confirmed" {
                    if canStatus { actionButton("Подтвердить", .green, r, "confirmed") }
                }
                if r.status == "confirmed" {
                    if canStatus { actionButton("Гости пришли", .green, r, "seated") }
                    // Время брони наступило, а гостей нет — «Не пришли» (no_show).
                    // Раньше была только «Отменить»: гостю уходил push «Бронь отменена»,
                    // депозит считался «поздняя отмена», а фильтр «Не пришли» пустовал.
                    if canCancel && ReservationText.started(r, now: now) { closeButton("Не пришли", r, "no_show") }
                    // Подтверждённую бронь сервер не даёт «отклонить»
                    // (tables.php: confirmed → seated|cancelled|no_show,
                    // иначе 409) — только отменить.
                    if canCancel { closeButton("Отменить", r, "cancelled") }
                } else if canCancel {
                    closeButton("Отклонить", r, "rejected")
                }
            }
        }
    }

    private func confirmTitle(_ a: ReservationPendingAction?) -> String {
        switch a?.status {
        case "no_show": return "Гости не пришли?"
        case "cancelled": return "Отменить бронь?"
        default: return "Отклонить бронь?"
        }
    }

    private func confirmButtonTitle(_ status: String) -> String {
        switch status {
        case "no_show": return "Отметить «Не пришли»"
        case "cancelled": return "Отменить бронь"
        default: return "Отклонить"
        }
    }

    private func confirmMessage(_ a: ReservationPendingAction) -> String {
        let r = a.reservation
        let who = (r.name ?? "").isEmpty ? "Гость" : (r.name ?? "")
        let head = "\(who), \(DateFmt.day(r.date)) в \(DateFmt.time(r.time))"
        guard let dep = ReservationText.depositOnClose(r, status: a.status, refundHours: vm.refundHours) else { return head }
        return head + "\n" + dep
    }

    private func closeButton(_ title: String, _ r: TableReservation, _ status: String) -> some View {
        Button(title) { confirmAction = ReservationPendingAction(reservation: r, status: status) }
            .font(.caption.weight(.semibold))
            .buttonStyle(.borderless)
            .foregroundColor(status == "no_show" ? Brand.amber : Color.red)
            .disabled(vm.busyId != nil)
    }

    private func actionButton(_ title: String, _ color: Color, _ r: TableReservation, _ status: String) -> some View {
        Button(title) { Task { await vm.setStatus(r, status) } }
            .font(.caption.weight(.semibold))
            .buttonStyle(.borderless)
            .foregroundColor(color)
            .disabled(vm.busyId != nil)   // нажатие на другую бронь во время запроса молча терялось
    }
}

// ============================================================================
//  Новая бронь по звонку — POST /api/seller/reservations
//  {date, time, guests, duration_min, table_id?, name, phone, comment}.
//  Сервер сразу ставит «Подтверждена»; занятость и вместимость стола — 409 с текстом.
// ============================================================================

private struct ReservationCreateSheet: View {
    let onCreated: (Date) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var phone = ""
    @State private var guests = 2
    @State private var day: Date = ShopTime.todayDate()
    @State private var time: Date = ReservationCreateSheet.defaultTime()
    @State private var duration = 120
    @State private var tableId = 0
    @State private var comment = ""
    @State private var tables: [RestaurantTable] = []
    @State private var sending = false
    @State private var error: String?
    /// Прошлое «Сохранить» кончилось обрывом/таймаутом/5xx — бронь могла создаться.
    /// Повтор только после явного подтверждения, иначе за один звонок две брони.
    @State private var outcomeUnknown = false
    @State private var confirmResave = false
    /// П-95.12: бронь создана и сервер сразу вернул ссылку на депозит — предлагаем скопировать.
    @State private var createdDepositUrl: String?

    private static let durations: [(Int, String)] = [
        (60, "1 ч"), (90, "1,5 ч"), (120, "2 ч"), (180, "3 ч"), (240, "4 ч"),
    ]

    /// Через час от «сейчас», округлено вверх до получаса — время по умолчанию.
    nonisolated private static func defaultTime() -> Date {
        let base = Date().addingTimeInterval(3600)
        let step: TimeInterval = 1800
        let rounded = (base.timeIntervalSinceReferenceDate / step).rounded(.up) * step
        return Date(timeIntervalSinceReferenceDate: rounded)
    }

    private static let hhmm: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone.autoupdatingCurrent   // как показывает DatePicker
        f.dateFormat = "HH:mm"
        return f
    }()

    private var selectedTable: RestaurantTable? { tables.first { $0.id == tableId } }

    /// Стол меньше компании — сервер ответит 409; говорим сразу.
    private var seatsProblem: String? {
        guard let t = selectedTable, let seats = t.seats, seats > 0, guests > seats else { return nil }
        return "За столом №\(t.number ?? "") мест: \(seats) — для \(guests) гостей выберите другой стол"
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Гость") {
                    TextField("Имя", text: $name)
                        .textContentType(.name)
                    TextField("Телефон", text: $phone)
                        .keyboardType(.phonePad)
                        .textContentType(.telephoneNumber)
                    Stepper("Гостей: \(guests)", value: $guests, in: 1...200)
                }
                .listRowBackground(Brand.card)
                Section("Когда") {
                    DatePicker("Дата", selection: $day, in: ShopTime.todayDate()..., displayedComponents: .date)
                    DatePicker("Время", selection: $time, displayedComponents: .hourAndMinute)
                    Picker("Длительность", selection: $duration) {
                        ForEach(Self.durations, id: \.0) { d in Text(d.1).tag(d.0) }
                    }
                }
                .environment(\.locale, Locale(identifier: "ru_RU"))
                .listRowBackground(Brand.card)
                if !tables.isEmpty {
                    Section("Стол") {
                        Picker("Стол", selection: $tableId) {
                            Text("Без стола").tag(0)
                            ForEach(tables) { t in
                                Text(tableTitle(t)).tag(t.id)
                            }
                        }
                        if let p = seatsProblem {
                            Text(p).font(.footnote).foregroundColor(Brand.red)
                        }
                    }
                    .listRowBackground(Brand.card)
                }
                Section("Комментарий") {
                    TextField("Пожелания гостя", text: $comment, axis: .vertical)
                        .lineLimit(1...4)
                }
                .listRowBackground(Brand.card)
                if let error {
                    Section { Text(error).font(.footnote).foregroundColor(Brand.red) }
                        .listRowBackground(Color.clear)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Brand.bg.ignoresSafeArea())
            .navigationTitle("Новая бронь")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Сохранить") {
                        if outcomeUnknown { confirmResave = true } else { save() }
                    }
                        .disabled(sending || seatsProblem != nil)
                }
            }
            .task { await loadTables() }
            .alert("Бронь создана", isPresented: depositAlertShown, presenting: createdDepositUrl) { url in
                Button("Скопировать ссылку на депозит") {
                    UIPasteboard.general.string = url
                    createdDepositUrl = nil
                    dismiss()
                }
                Button("Готово", role: .cancel) {
                    createdDepositUrl = nil
                    dismiss()
                }
            } message: { _ in
                Text("Для брони нужен депозит. Отправьте гостю ссылку на оплату.")
            }
            .confirmationDialog("Бронь могла сохраниться", isPresented: $confirmResave, titleVisibility: .visible) {
                Button("Всё равно сохранить") { save() }
                Button("Не сохранять", role: .cancel) {}
            } message: {
                Text("Проверьте список броней: если она там есть, повторное сохранение создаст вторую бронь.")
            }
        }
    }

    private var depositAlertShown: Binding<Bool> {
        Binding(get: { createdDepositUrl != nil },
                set: { shown in if !shown && createdDepositUrl != nil { createdDepositUrl = nil } })
    }

    private func tableTitle(_ t: RestaurantTable) -> String {
        var s = "№" + (t.number ?? "—")
        if let seats = t.seats, seats > 0 { s += " · мест: \(seats)" }
        if let z = t.zone, !z.isEmpty { s += " · " + z }
        return s
    }

    /// Справочник столов — раздел «Настройки» (у хостес без этого права 403):
    /// тогда бронь создаётся без стола, стол назначат при посадке.
    private func loadTables() async {
        guard tables.isEmpty, Session.shared.can("settings") else { return }
        if let list = try? await API.shared.tables() {
            tables = list.filter { $0.isActive != false && $0.id > 0 }
        }
    }

    private func save() {
        guard !sending else { return }
        sending = true
        error = nil
        let dateStr = DateFmt.ymd(day)
        let timeStr = Self.hhmm.string(from: time)
        let chosenDay = day
        let tid: Int? = tableId > 0 ? tableId : nil
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let ph = phone.trimmingCharacters(in: .whitespacesAndNewlines)
        let cm = comment.trimmingCharacters(in: .whitespacesAndNewlines)
        let g = guests
        let dur = duration
        Task { @MainActor in
            defer { sending = false }
            do {
                let ack = try await API.shared.createReservation(
                    date: dateStr, time: timeStr, guests: g, durationMin: dur,
                    tableId: tid, name: n, phone: ph, comment: cm)
                onCreated(chosenDay)
                if let url = ack.depositUrl {
                    createdDepositUrl = url
                } else {
                    dismiss()
                }
            } catch is CancellationError {
                return
            } catch {
                if API.keyedOutcomeUnknown(error) {
                    // Таймаут/обрыв/5xx: сервер мог бронь уже создать — перечитываем список
                    // и не даём молча нажать «Сохранить» ещё раз.
                    outcomeUnknown = true
                    onCreated(chosenDay)
                    self.error = "Бронь могла сохраниться — проверьте список, прежде чем сохранять снова"
                } else {
                    self.error = error.localizedDescription
                }
            }
        }
    }
}
