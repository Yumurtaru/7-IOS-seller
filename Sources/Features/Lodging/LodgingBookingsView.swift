import SwiftUI
import Combine

// ============================================================================
//  Брони жилья: кто заезжает сегодня, подтверждение, заселение, выселение.
// ----------------------------------------------------------------------------
//  Кнопки показываются ровно по переходам, которые разрешает сервер
//  (routes/seller_lodging.php), и только при нужном праве:
//      держим (hold)  → Подтвердить | Отменить      (заселить нельзя)
//      ожидает        → Подтвердить | Заселить** | Отменить
//      подтверждена   → Заселить** | Незаезд* | Отменить*
//      гость заехал   → Выселить
//  * по датам: незаезд — от дня заезда до конца проживания, отмена — только
//    до дня заезда (Lodging::cancelBlocked).
//  ** не раньше чем за сутки до заезда (А110, routes/seller_lodging.php).
//  Иначе продавец жал бы кнопку и получал 422 «Из статуса … так нельзя».
//
//  Удержание при незаезде считает сервер и возвращает в ответе — показываем
//  его как есть, сами ничего не считаем.
// ============================================================================

@MainActor
final class LodgingBookingsViewModel: ObservableObject {
    @Published var items: [LodgingBooking] = []
    @Published var today: LodgingToday?
    @Published var status: String = ""
    @Published var state: LoadState = .idle
    @Published var error: String?
    @Published var info: String?

    /// Запрос в полёте: быстрое переключение чипов давало гонку — ответ по
    /// «Ожидают» приходил последним и перезатирал список «Заселены».
    private var task: Task<Void, Never>?

    // А1434: постраничная загрузка. На странице 50 броней; «Показать ещё» дозапрашивает
    // следующую. Счётчик gen растёт при каждом перечитывании/смене чипа: ответ с
    // устаревшим gen (старый фильтр, обновление поверх догрузки) отбрасывается.
    static let pageSize = 100   // максимум сервера (до постраничной загрузки брали до 200 сразу)
    private var gen = 0
    private var page = 1
    /// Есть ли ещё страницы. Старый сервер has_more не шлёт -> false (список целый, как раньше).
    @Published var hasMore = false
    @Published var loadingMore = false
    /// Сбой догрузки: список не стираем, показываем под ним с «Повторить».
    @Published var moreError: String?

    /// silent = true — тихое обновление (возврат на вкладку, фон, push, после действия): если список уже
    /// показан, свежая первая страница сливается по id, а догруженные страницы не схлопываются.
    /// false — полный сброс до первой страницы («потянуть вниз», смена чипа).
    func load(silent: Bool = false) async {
        let quiet = silent && state == .loaded && !items.isEmpty
        task?.cancel()
        gen += 1
        loadingMore = false
        if !quiet {
            moreError = nil
            if items.isEmpty { state = .loading }
            error = nil
            info = nil
        }
        let asked = status
        let my = gen
        let t = Task { @MainActor in
            await self.reload(asked, gen: my, quiet: quiet)
        }
        task = t
        await t.value
    }

    private func reload(_ asked: String, gen my: Int, quiet: Bool = false) async {
        do {
            let resp = try await API.shared.lodgingBookings(status: asked.isEmpty ? nil : asked,
                                                           page: 1, perPage: Self.pageSize)
            // Ответ устаревшего запроса не применяем.
            guard !Task.isCancelled, asked == status, my == gen else { return }
            let fresh = Self.unique(resp.items ?? [])
            today = resp.today   // «сегодня» — только с первой страницы
            LodgingFormat.noteServerToday(resp.today?.date)
            if quiet && items.count > Self.pageSize {
                // Догружено больше одной страницы: свежая первая страница сверху, остальное — без дублей.
                // Без dropFirst: новая бронь сдвигает старые, и бронь с края первой страницы иначе пропадала.
                let ids = Set(fresh.map { $0.id })
                items = fresh + items.filter { !ids.contains($0.id) }
            } else {
                items = fresh
                page = 1
                hasMore = resp.hasMore ?? false
            }
            state = .loaded
        } catch is CancellationError {
        } catch {
            // Ошибка запроса по прежнему чипу — уже не про то, что на экране.
            guard asked == status, my == gen else { return }
            if quiet { return }
            if items.isEmpty { state = .failed(error.localizedDescription) }
            else { self.error = error.localizedDescription }
        }
    }

    /// «Показать ещё»: следующая страница. Дубли по id отбрасываем (бронь могла
    /// сдвинуться между страницами), сбой не стирает уже загруженное.
    func loadMore() async {
        guard hasMore, !loadingMore, state == .loaded else { return }
        let asked = status
        let my = gen
        let next = page + 1
        loadingMore = true
        moreError = nil
        do {
            let resp = try await API.shared.lodgingBookings(status: asked.isEmpty ? nil : asked,
                                                           page: next, perPage: Self.pageSize)
            guard !Task.isCancelled, asked == status, my == gen else { return }
            let known = Set(items.map { $0.id })
            let add = Self.unique((resp.items ?? []).filter { !known.contains($0.id) })
            items += add
            page = next
            // Страница из одних дублей при has_more=true — идём дальше, но не зацикливаемся:
            // has_more приходит от сервера, следующая страница сдвинется.
            hasMore = resp.hasMore ?? false
            loadingMore = false
        } catch is CancellationError {
            if my == gen { loadingMore = false }
        } catch {
            guard my == gen else { return }
            loadingMore = false
            moreError = error.localizedDescription
        }
    }

    private static func unique(_ list: [LodgingBooking]) -> [LodgingBooking] {
        var seen = Set<Int>()
        return list.filter { seen.insert($0.id).inserted }
    }

    func setStatus(_ s: String) {
        // Новый чип — старые брони убираем: при сбое под «Заселены» оставались «Ожидают».
        if s != status { items = []; hasMore = false; moreError = nil }
        status = s
        Task { await load() }
    }

    /// Бронь, по которой уже идёт переход: двойное «Подтвердить» слало два.
    @Published var actingId: Int?
    /// true — переход принят сервером. Окно причины отмены/незаезда ждёт этого
    /// ответа: раньше оно закрывалось сразу, и при отказе набранная причина пропадала.
    @discardableResult
    func apply(_ booking: LodgingBooking, _ to: String, note: String? = nil) async -> Bool {
        // Старую ошибку сбрасываем: окно причины показывает error ?? info,
        // и при занятости вместо «Дождитесь…» всплывала прошлая ошибка.
        guard actingId == nil else { error = nil; info = "Дождитесь завершения предыдущего действия"; return false }
        actingId = booking.id
        defer { actingId = nil }
        error = nil
        info = nil
        do {
            let ack = try await API.shared.setLodgingBookingStatus(id: booking.id, status: to, note: note)
            // Три РАЗНЫЕ вещи (см. Lodging::cancel): penalty — сколько объект
            // ВПРАВЕ взять с гостя, paid — сколько реально прошло через
            // площадку, refund — возврат из полученного. За проживание площадка
            // денег не принимает, поэтому обычно paid = 0, и говорить
            // «удержано» нельзя: продавец решал, что деньги уже списаны, и не
            // выставлял счёт гостю сам.
            let paid = ack.paid ?? 0
            if let p = ack.penalty, p > 0 {
                if paid >= p {
                    // Круг Г: приложение деньги не возвращает — продавец возвращает гостю сам.
                    info = "Удержано \(Money.rub(p))"
                        + ((ack.refund ?? 0) > 0 ? ", верните гостю \(Money.rub(ack.refund))" : "")
                } else if paid > 0 {
                    // Через площадку прошло меньше удержания: разница остаётся
                    // требованием объекта к гостю, а не списанием.
                    info = "Удержано \(Money.rub(paid)) из \(Money.rub(p)) — остаток объект вправе взять с гостя сам"
                } else {
                    info = "Объект вправе удержать \(Money.rub(p)) — через площадку оплаты не было, счёт гостю выставляете сами"
                }
            } else if (ack.refund ?? 0) > 0 {
                info = "Верните гостю \(Money.rub(ack.refund))"
            }
            // load() начинает с error = nil; info = nil — раньше текст об
            // удержании и возврате стирался, не успев появиться. Ставим после.
            let note = info
            await load()  // после действия — как раньше, полное перечитывание: статус брони в хвосте не устареет
            info = note
            return true
        } catch {
            let msg = error.localizedDescription
            // 409 «статус только что изменился» — список надо перечитать.
            await load()  // после действия — как раньше, полное перечитывание: статус брони в хвосте не устареет
            // Ошибку — после перезагрузки: иначе она стиралась, и кнопка
            // «Заселить» на 403/409/422 выглядела неработающей.
            self.error = msg
            return false
        }
    }

    /// keys — ключи повтора окна брони (живут, пока окно открыто).
    func createCounter(_ body: [String: Any?], keys: IdempotencyKeys? = nil) async -> Bool {
        error = nil
        do {
            let ack = try await API.shared.createLodgingBooking(body, keys: keys)
            await load()
            info = "Бронь создана на \(Money.rub(ack.total))"
            return true
        } catch {
            var msg = error.localizedDescription
            // Обрыв связи или таймаут: бронь могла уже создаться и занять даты.
            // Раньше список не перечитывался, и повторное «Создать бронь» давало
            // вторую бронь (или «всё занято» без объяснения). Перечитываем и
            // просим сверить список перед повтором. load() стирает error — текст после.
            if let e = error as? APIError {
                switch e {
                case .network, .timeout:
                    msg += ". Бронь могла создаться — проверьте список броней, прежде чем создавать снова."
                    await load()
                default: break
                }
            }
            self.error = msg
            return false
        }
    }
}

struct LodgingBookingsView: View {
    @StateObject private var vm = LodgingBookingsViewModel()
    @EnvironmentObject var poller: NewOrderPoller
    @EnvironmentObject var router: DeepLinkRouter
    @State private var sheet: LodgingBookingsSheet?

    private let filters: [(String, String)] = [
        ("", "Все"),
        ("pending", "Ожидают"),
        ("confirmed", "Подтверждены"),
        ("checked_in", "Заселены"),
        ("checked_out", "Выехали"),
        ("cancelled", "Отменены"),
        // Сервер принимает и эти два, а без чипов их было видно только в «Все».
        ("no_show", "Незаезды"),
        ("hold", "Держим"),
    ]

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let err = vm.error { InlineErrorBar(message: err) }
                if let ok = vm.info {
                    Text(ok).font(.footnote.weight(.semibold))
                        .foregroundColor(Brand.onFill)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(Brand.green)
                }
                todayBar
                filterRow
                List {
                    ForEach(vm.items) { b in
                        LodgingBookingCard(booking: b, serverToday: vm.today?.date, onChat: {
                            if let oid = b.orderId, oid > 0 { sheet = .chat(oid) }
                        }, onEdit: editAction(b)) { to in
                            if to == "cancelled" || to == "no_show" {
                                sheet = .note(LodgingNoteTarget(booking: b, status: to))
                            } else {
                                Task { await vm.apply(b, to) }
                            }
                        }
                        .listRowBackground(Brand.card)
                    }
                    // А1434: «Показать ещё» — только если сервер сказал has_more.
                    if vm.hasMore || vm.moreError != nil {
                        moreRow
                            .listRowBackground(Brand.card)
                    }
                }
                .listStyle(.insetGrouped)
                .scrollContentBackground(.hidden)
                .refreshable { await vm.load() }
                .listState(vm.state, isEmpty: vm.items.isEmpty,
                           emptyIcon: "calendar.badge.clock", emptyTitle: "Броней нет",
                           emptySubtitle: "Здесь появятся заявки гостей и брони, созданные от стойки",
                           retry: { Task { await vm.load() } })
            }
            .background(Brand.bg.ignoresSafeArea())
            .navigationTitle("Брони")
            .toolbar {
                ToolbarItem(placement: .principal) { ShopSwitcherMenu() }
                // Бронь от стойки занимает даты — сервер требует право
                // «Заказы → смена статуса»; без него кнопка давала 403.
                if Session.shared.can("orders.status") {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        // Лист показывает vm.error: ошибка прошлого действия со
                        // списка («Заселить» и т.п.) не должна выглядеть отказом брони.
                        Button { vm.error = nil; sheet = .counter } label: { Image(systemName: "plus") }
                    }
                }
            }
            .sheet(item: $sheet) { route in
                switch route {
                case .note(let t):
                    LodgingNoteSheet(target: t, vm: vm)
                case .counter:
                    LodgingCounterBookingSheet(vm: vm)
                case .chat(let oid):
                    OrderChatView(orderId: oid).id(oid)
                case .move(let b):
                    LodgingBookingMoveSheet(booking: b) { bookingMoved() }
                }
            }
            .task { await vm.load(silent: true) }
            // Поллер нашёл новую бронь — открытый список перечитываем сам,
            // иначе звенело, а на экране её не было до «потянуть вниз».
            .onChange(of: poller.newCount) { n in
                if n > 0 { Task { await vm.load(silent: true) } }
            }
            // Из фона — перечитываем: «Заезды/Выезды сегодня» и кнопки по датам
            // оставались вчерашними, отмены гостей не были видны до «потянуть вниз».
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
                Task { await vm.load(silent: true) }
            }
            // Push о брони (новая, отмена гостем, заявка) без type: на открытом
            // приложении поллер его не видит, и тап давал старый список.
            // Перечитываем и показываем «Все», чтобы бронь не пряталась за чипом.
            .onReceive(router.$requestedTab.receive(on: DispatchQueue.main)) { t in
                guard t == "orders" else { return }
                if vm.status.isEmpty { Task { await vm.load(silent: true) } } else { vm.setStatus("") }
            }
            // Круг Г: push «сообщение гостя» (order_chat) — переписка по брони открывается
            // здесь же (раньше MainTabView сбрасывал переход, и ответить гостю было нельзя).
            .onReceive(router.$openChatForOrderId.receive(on: DispatchQueue.main)) { id in
                guard let id else { return }
                router.openChatForOrderId = nil
                router.openOrderId = nil
                sheet = .chat(id)
            }
        }
    }

    /// Круг К: «Изменить бронь» — только с правом «Заказы → смена статуса».
    private func editAction(_ b: LodgingBooking) -> (() -> Void)? {
        guard Session.shared.can("orders.status") else { return nil }
        return {
            vm.error = nil
            sheet = .move(b)
        }
    }

    /// Круг К: бронь изменена — перечитать список и сказать об этом.
    private func bookingMoved() {
        Task {
            await vm.load()
            vm.info = "Бронь изменена"
        }
    }

    private var moreRow: some View {
        VStack(spacing: 6) {
            if let e = vm.moreError {
                Text(e).font(.footnote).foregroundColor(Brand.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Button {
                Task { await vm.loadMore() }
            } label: {
                HStack {
                    Spacer()
                    if vm.loadingMore { ProgressView() }
                    else { Text(vm.moreError == nil ? "Показать ещё" : "Повторить").font(.subheadline.weight(.semibold)) }
                    Spacer()
                }
            }
            .buttonStyle(.borderless)
            .disabled(vm.loadingMore)
        }
    }

    private var todayBar: some View {
        HStack(spacing: 0) {
            todayCell("Заезды", vm.today?.arrivals ?? 0, Brand.accent)
            todayCell("Выезды", vm.today?.departures ?? 0, Brand.amber)
            todayCell("Проживают", vm.today?.staying ?? 0, Brand.green)
        }
        .padding(.vertical, 10)
        .background(Brand.card)
    }

    private func todayCell(_ title: String, _ value: Int, _ color: Color) -> some View {
        VStack(spacing: 2) {
            Text("\(value)").font(.title3.weight(.bold)).foregroundColor(color)
            Text(title).font(.caption2).foregroundColor(Brand.muted)
        }
        .frame(maxWidth: .infinity)
    }

    private var filterRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(filters, id: \.0) { key, label in
                    FilterChip(title: label, selected: vm.status == key) { vm.setStatus(key) }
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
        }
    }
}

/// Листы экрана — одним .sheet(item:): несколько .sheet на одном view
/// SwiftUI отрабатывает непредсказуемо.
enum LodgingBookingsSheet: Identifiable {
    case note(LodgingNoteTarget)
    case counter
    case chat(Int)
    case move(LodgingBooking)

    var id: String {
        switch self {
        case .move(let b): return "move-\(b.id)"
        case .note(let t): return "note-\(t.id)"
        case .chat(let oid): return "chat-\(oid)"
        case .counter:     return "counter"
        }
    }
}

/// Бронь + статус, в который её переводят: нужен комментарий (причина).
struct LodgingNoteTarget: Identifiable {
    let booking: LodgingBooking
    let status: String
    var id: String { "\(booking.id)-\(status)" }
}

private struct LodgingBookingCard: View {
    let booking: LodgingBooking
    /// today.date из ответа списка — «сегодня» сервера (Москва). nil — старый сервер.
    let serverToday: String?
    /// Круг Г: «Написать гостю» — чат по заказу брони.
    let onChat: () -> Void
    /// Круг К: «Изменить бронь» (nil — нет права).
    var onEdit: (() -> Void)? = nil
    let onAction: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(booking.unitTitle ?? "Объект")
                        .font(.subheadline.weight(.semibold)).foregroundColor(Brand.text)
                    Text("\(LodgingFormat.fullDate(booking.dateFrom)) — \(LodgingFormat.fullDate(booking.dateTo)) · \(LodgingFormat.nights(booking.nights))")
                        .font(.caption).foregroundColor(Brand.muted)
                    Text(LodgingFormat.guests(booking.adults, booking.children)
                         + ((booking.rooms ?? 1) > 1 ? " · \(LodgingFormat.rooms(booking.rooms))" : ""))
                        .font(.caption).foregroundColor(Brand.muted)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 4) {
                    Text(Money.rub(booking.total)).font(.subheadline.weight(.semibold))
                        .foregroundColor(Brand.text)
                    LodgingPill(text: LodgingFormat.statusTitle(booking),
                                color: LodgingFormat.statusColor(booking.status))
                }
            }
            if let name = booking.guestName, !name.isEmpty {
                Text(name + (booking.guestPhone.map { " · \($0)" } ?? ""))
                    .font(.footnote).foregroundColor(Brand.text)
            }
            if let plan = booking.ratePlan, !plan.isEmpty {
                Text("Тариф: \(plan)").font(.caption).foregroundColor(Brand.muted)
            }
            if (booking.touristTax ?? 0) > 0 {
                Text("Туристический налог \(Money.rub(booking.touristTax)) — гость платит на месте")
                    .font(.caption).foregroundColor(Brand.muted)
            }
            if (booking.prepay ?? 0) > 0 {
                // Круг Г: касса пишет в журнал брони, а не в заказ — payment_status остаётся pending.
                // Оплачено по сумме (paid ≥ предоплаты) — то же, что «оплачена».
                let prepayPaid = Self.prepayIsPaid(booking)
                let prepayWord = prepayPaid ? "оплачена" : "не оплачена"
                Text("Предоплата \(Money.rub(booking.prepay)) — \(prepayWord)")
                    .font(.caption)
                    .foregroundColor(prepayPaid ? Brand.green : Brand.amber)
            }
            if let pen = booking.penaltyAmount, pen > 0, booking.status == "cancelled" || booking.status == "no_show" {
                Text(Self.penaltyLine(pen, paid: booking.paid))
                    .font(.caption).foregroundColor(Brand.amber)
            }
            if let money = Self.moneyLine(booking) {
                Text(money).font(.caption).foregroundColor(Brand.muted)
            }
            // Паритет с Android: номер заказа брони и статус его оплаты — по нему
            // бронь ищут в «Заказах» и сверяют оплату.
            if let n = booking.dailyNumber {
                // При предоплате её статус уже написан строкой выше — не дублируем.
                let pay = (booking.prepay ?? 0) > 0 ? "" : PaymentLabels.status(booking.paymentStatus)
                Text("Заказ №\(n)" + (pay.isEmpty ? "" : " · \(pay)"))
                    .font(.caption).foregroundColor(Brand.muted)
            }
            // Паритет с Android: время заезда и выезда объекта прямо в карточке.
            if let times = checkTimes {
                Text(times).font(.caption).foregroundColor(Brand.muted)
            }
            if let c = booking.guestComment, !c.isEmpty {
                Text("Гость: \(c)").font(.caption).foregroundColor(Brand.muted)
            }
            if let n = booking.sellerNote, !n.isEmpty {
                Text("Заметка: \(n)").font(.caption).foregroundColor(Brand.muted)
            }
            if !actions.isEmpty || (booking.orderId ?? 0) > 0 || canEdit {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(actions, id: \.0) { status, title, color in
                            LodgingActionButton(title: title, color: color) { onAction(status) }
                        }
                        if canEdit, let edit = onEdit {
                            LodgingActionButton(title: "Изменить бронь", color: Brand.accent.opacity(0.15),
                                                textColor: Brand.accent) { edit() }
                        }
                        if (booking.orderId ?? 0) > 0 {
                            LodgingActionButton(title: "Написать гостю", color: Brand.accent.opacity(0.15),
                                                textColor: Brand.accent) { onChat() }
                        }
                    }
                }
            }
            if let opens = checkInHiddenUntil {
                Text("Заселить можно с \(opens)").font(.caption).foregroundColor(Brand.muted)
            }
        }
        .padding(.vertical, 4)
    }

    /// Круг К: изменить можно бронь «держим / ожидает / подтверждена / заселён».
    private var canEdit: Bool {
        guard onEdit != nil else { return false }
        return ["hold", "pending", "confirmed", "checked_in"].contains(booking.status ?? "")
    }

    /// Только переходы, которые разрешает сервер для текущего статуса И для
    /// текущей даты (Lodging::cancelBlocked):
    ///   • «Незаезд» — не раньше дня заезда (после конца проживания сервер тоже разрешает);
    ///   • «Отменить» подтверждённую — только до дня заезда, дальше сервер
    ///     отвечает «отметьте Заселён или Незаезд».
    /// Без этих окон продавец жал кнопку и получал 422 на ровном месте.
    /// «Заселить» — не раньше чем за сутки до заезда (А110: date_from > сегодня
    /// сервера + 1 день → 422 «Отметить «Заехал» можно с …»). «Сегодня» — по
    /// серверу (today.date), как на сайте; из него и даты телефона по Москве
    /// берём более позднюю: список, открытый с вечера, не прячет кнопку лишние
    /// сутки. Нет даты сервера (старый сервер, правила там нет) или даты заезда —
    /// кнопку не прячем: в сомнении решает сервер, его текст показываем.
    private var checkInOpensYmd: String? {
        guard let srv = serverToday, LodgingBookingCard.isYmd(srv) else { return nil }
        let from = String((booking.dateFrom ?? "").prefix(10))
        guard LodgingBookingCard.isYmd(from), let opens = LodgingBookingCard.shiftYmd(from, by: -1) else { return nil }
        let today = max(srv, LodgingFormat.todayYmd())
        return opens > today ? opens : nil
    }

    /// Предоплата оплачена: по сумме оплачено (≥ предоплаты), иначе по статусу заказа (старый сервер).
    private static func prepayIsPaid(_ b: LodgingBooking) -> Bool {
        if let paid = b.paid, let pre = b.prepay, pre > 0, paid >= pre { return true }
        return b.paymentStatus == "paid"
    }

    private static func penaltyLine(_ pen: Decimal, paid: Decimal?) -> String {
        if (paid ?? 0) >= pen { return "Удержание \(Money.rub(pen)) — из оплаченного" }
        return "Удержание \(Money.rub(pen)) — выставьте гостю"
    }

    /// «оплачено N ₽, остаток M ₽, доп. услуги K ₽» — части только при наличии поля.
    private static func moneyLine(_ b: LodgingBooking) -> String? {
        var parts: [String] = []
        if let p = b.paid { parts.append("оплачено \(Money.rub(p))") }
        if let d = b.due, d > 0 { parts.append("остаток \(Money.rub(d))") }
        if let f = b.folioDue, f > 0 { parts.append("доп. услуги \(Money.rub(f))") }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    /// «Заезд с 14:00, выезд до 12:00» (check_in_from / check_out_until; секунды
    /// сервера отрезаем). Нет ни одного времени — строки нет.
    private var checkTimes: String? {
        func hm(_ s: String?) -> String? {
            let t = (s ?? "").trimmingCharacters(in: .whitespaces)
            return t.isEmpty ? nil : String(t.prefix(5))
        }
        let parts = [hm(booking.checkInFrom).map { "Заезд с \($0)" },
                     hm(booking.checkOutUntil).map { "выезд до \($0)" }].compactMap { $0 }
        guard !parts.isEmpty else { return nil }
        let line = parts.joined(separator: ", ")
        return line.prefix(1).uppercased() + line.dropFirst()
    }

    /// «ДД.ММ.ГГГГ», с которого можно заселить, — если кнопка сейчас спрятана.
    private var checkInHiddenUntil: String? {
        guard Session.shared.can("orders.status"),
              booking.status == "pending" || booking.status == "confirmed",
              let o = checkInOpensYmd else { return nil }
        let p = o.split(separator: "-")
        return p.count == 3 ? "\(p[2]).\(p[1]).\(p[0])" : nil
    }

    private static func isYmd(_ s: String) -> Bool {
        s.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil
    }

    /// Сдвиг гражданской даты «yyyy-MM-dd» на n дней (в UTC — без переходов времени).
    private static func shiftYmd(_ s: String, by n: Int) -> String? {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd"
        guard let d = f.date(from: s) else { return nil }
        return f.string(from: d.addingTimeInterval(TimeInterval(n) * 86_400))
    }

    private var actions: [(String, String, Color)] {
        // «Сегодня» по Москве: окна разрешённых действий сервер считает по
        // своему времени (DateFmt.ymdMoscow — тот же приём, что в продажах
        // кассы). У телефона в другом поясе кнопка появлялась бы на сутки
        // раньше или позже сервера.
        // Круг Г: «сегодня» — по городу объекта (today.date сервера); нет его (старый сервер) — Москва.
        // В сомнении кнопку не прячем: решает сервер, его текст покажем.
        let today: String = {
            if let srv = serverToday, LodgingBookingCard.isYmd(srv) { return srv }
            return LodgingFormat.todayYmd()
        }()
        let from = String((booking.dateFrom ?? "").prefix(10))
        // Права ровно те, что проверяет сервер: отмена и незаезд — «Отмена
        // заказов», остальные переходы — «Смена статуса». Иначе сотрудник жал
        // кнопку и получал «Недостаточно прав».
        let canStatus = Session.shared.can("orders.status")
        let canCancel = Session.shared.can("orders.cancel")
        var out: [(String, String, Color)] = []
        switch booking.status ?? "" {
        case "hold":
            // Из «Держим» сервер разрешает только подтверждение и отмену:
            // заселить неподтверждённую бронь нельзя.
            if canStatus { out.append(("confirmed", "Подтвердить", Brand.accent)) }
            if canCancel { out.append(("cancelled", "Отменить", Brand.red)) }
        case "pending":
            if canStatus {
                out.append(("confirmed", "Подтвердить", Brand.accent))
                if checkInOpensYmd == nil { out.append(("checked_in", "Заселить", Brand.green)) }
            }
            if canCancel { out.append(("cancelled", "Отменить", Brand.red)) }
        case "confirmed":
            if canStatus && checkInOpensYmd == nil { out.append(("checked_in", "Заселить", Brand.green)) }
            // Сервер разрешает незаезд и после выезда (окно не закрыто) — как Android.
            if canCancel && today >= from {
                out.append(("no_show", "Незаезд", Brand.amber))
            }
            if canCancel && today <= from {
                out.append(("cancelled", "Отменить", Brand.red))
            }
        case "checked_in":
            if canStatus { out.append(("checked_out", "Выселить", Brand.accent)) }
        default:
            break
        }
        return out
    }
}

/// Причина отмены или незаезда — уходит в заметку брони и в письмо гостю.
private struct LodgingNoteSheet: View {
    let target: LodgingNoteTarget
    @ObservedObject var vm: LodgingBookingsViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var note = ""
    /// Окно закрывается только после ответа сервера: раньше оно закрывалось
    /// сразу, отказ (403/409/422, нет связи) уходил в полосу под листом, а
    /// набранная причина для гостя пропадала — её приходилось писать заново.
    @State private var sending = false
    @State private var sendError: String?

    /// Круг Г: приложение деньги не возвращает — если по брони есть оплата, напоминаем вернуть гостю самим.
    private var footerText: String {
        let paid = target.booking.paid ?? 0
        if target.status == "no_show" {
            let base = "Незаезд: сервер посчитает удержание по правилам объекта."
            return paid > 0 ? "\(base) Оплачено \(Money.rub(paid)) — остаток верните гостю сами." : base
        }
        let base = "Отмена объектом — без удержания с гостя."
        return paid > 0 ? "\(base) Оплачено \(Money.rub(paid)) — верните гостю эту сумму сами: деньги автоматически не вернутся." : base
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Причина (её увидит гость)", text: $note, axis: .vertical).lineLimit(2...5)
                } footer: {
                    Text(footerText)
                }
                Section {
                    if let e = sendError {
                        Text(e).font(.footnote).foregroundColor(Brand.red)
                    }
                    Button(role: .destructive) {
                        guard !sending else { return }
                        sending = true
                        sendError = nil
                        let text = note
                        Task {
                            let ok = await vm.apply(target.booking, target.status, note: text)
                            sending = false
                            if ok { dismiss() } else { sendError = vm.error ?? vm.info }
                        }
                    } label: {
                        HStack {
                            Text(target.status == "no_show" ? "Отметить незаезд" : "Отменить бронь")
                            if sending { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(sending)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Brand.bg.ignoresSafeArea())
            .navigationTitle(target.status == "no_show" ? "Незаезд" : "Отмена брони")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .navigationBarLeading) { Button("Назад") { dismiss() } } }
        }
        // Причину для гостя смахивание листа вниз стирало без вопроса — её
        // писали заново. С набранным текстом закрыть — только кнопкой «Назад».
        .interactiveDismissDisabled(sending || !note.isEmpty)
    }
}

/// Бронь «от стойки»: гость позвонил или пришёл. Оплата — на месте, поэтому
/// заказ и комиссия площадки тут не создаются (так сделано на сервере).
private struct LodgingCounterBookingSheet: View {
    @ObservedObject var vm: LodgingBookingsViewModel
    @Environment(\.dismiss) private var dismiss
    /// Ключ повтора — на это окно брони (закрыли — пропал).
    @State private var idem = IdempotencyKeys.form()

    @State private var units: [LodgingUnit] = []
    @State private var unitsError: String?
    @State private var unitId: Int = 0
    @State private var from = Date()
    @State private var to = Calendar.current.date(byAdding: .day, value: 1, to: Date()) ?? Date()
    @State private var adults = 2
    @State private var children = 0
    @State private var rooms = 1
    @State private var guestName = ""
    @State private var guestPhone = ""
    @State private var comment = ""
    @State private var plans: [LodgingRatePlan] = []
    @State private var planId: Int = 0
    @State private var isSaving = false
    /// Круг Б (аудит ошибок №4): тарифы объекта не загрузились / ещё грузятся — бронь не создаём:
    /// иначе она молча ушла бы по базовой цене, хотя гостю продали другой тариф.
    @State private var plansError: String?
    @State private var plansLoading = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    // Только опубликованные и сдающиеся посуточно: по остальным
                    // сервер отвечает 409 («Объект снят с публикации» /
                    // «сдаётся только на длительный срок») — и делал это уже
                    // после того, как администратор заполнил всю форму.
                    Picker("Объект", selection: $unitId) {
                        Text("Выберите").tag(0)
                        ForEach(units) { u in Text(u.unitTitle).tag(u.id) }
                    }
                    if !plans.isEmpty {
                        Picker("Тариф", selection: $planId) {
                            Text("Базовый").tag(0)
                            ForEach(plans) { p in Text(p.name ?? "Тариф").tag(p.id) }
                        }
                    }
                    if let pe = plansError {
                        Button { Task { await loadPlans() } } label: {
                            Text("Тарифы не загрузились: \(pe) · Повторить")
                                .font(.footnote).foregroundColor(Brand.red)
                        }
                    }
                } header: {
                    Text("Объект")
                } footer: {
                    if let e = unitsError {
                        Text(e).foregroundColor(Brand.red)
                    } else if units.isEmpty {
                        Text("Нет объектов, которые можно забронировать: нужен опубликованный объект с посуточной сдачей.")
                    }
                }
                Section {
                    // Прошедшие даты сервер не принимает («Эти даты уже прошли»),
                    // выезд — строго позже заезда.
                    DatePicker("Заезд", selection: $from, in: Date()..., displayedComponents: .date)
                    // Нижняя граница — следующий день: выезд в день заезда колесо
                    // давало выбрать, а «Создать бронь» молча становилась серой.
                    DatePicker("Выезд", selection: $to, in: minCheckout..., displayedComponents: .date)
                } header: {
                    Text("Даты")
                }
                Section("Гости") {
                    Stepper("Взрослых: \(adults)", value: $adults, in: 1...20)
                    Stepper("Детей: \(children)", value: $children, in: 0...20)
                    Stepper("Номеров: \(rooms)", value: $rooms, in: 1...20)
                }
                Section {
                    TextField("Имя гостя", text: $guestName)
                    TextField("Телефон", text: $guestPhone.phoneInput).keyboardType(.phonePad)
                    TextField("Комментарий", text: $comment, axis: .vertical).lineLimit(2...4)
                } header: {
                    Text("Гость")
                } footer: {
                    Text("Бронь сразу подтверждена и занимает даты в календаре. Оплата — на месте: заказ и сервисный сбор площадки по ней не создаются.")
                }
                Section {
                    // Ошибку показываем здесь: баннер родительского экрана
                    // спрятан под листом, и отказ сервера («На эти даты всё
                    // занято», «Минимальный срок проживания больше») выглядел
                    // как сломанная кнопка — форма просто не закрывалась.
                    if let err = vm.error {
                        Text(err).font(.footnote).foregroundColor(Brand.red)
                    }
                    if datesInPast {
                        Text("Заезд не может быть в прошлом по времени площадки (Москва).")
                            .font(.footnote).foregroundColor(Brand.red)
                    }
                    // Причина серой кнопки: выбран пункт «Выберите» вместо объекта.
                    if unitId == 0 && !units.isEmpty {
                        Text("Выберите объект — без него бронь не создать.")
                            .font(.footnote).foregroundColor(Brand.amber)
                    }
                    if plansError != nil {
                        Text("Тарифы объекта не загрузились — нажмите «Повторить» выше, иначе бронь ушла бы по базовой цене.")
                            .font(.footnote).foregroundColor(Brand.amber)
                    }
                    Button {
                        Task { await save() }
                    } label: {
                        HStack { Spacer(); if isSaving { ProgressView() } else { Text("Создать бронь").bold() }; Spacer() }
                    }
                    .disabled(isSaving || unitId == 0 || datesInPast || plansLoading || plansError != nil
                              || LodgingFormat.iso(to) <= LodgingFormat.iso(from))
                }
            }
            .scrollContentBackground(.hidden)
            .background(Brand.bg.ignoresSafeArea())
            .navigationTitle("Бронь от стойки")
            .navigationBarTitleDisplayMode(.inline)
            // Пока бронь уходит — не закрываем (ключ повтора живёт с окном).
            .toolbar { ToolbarItem(placement: .navigationBarLeading) { Button("Отмена") { dismiss() }.disabled(isSaving) } }
            .task {
                do {
                    let resp = try await API.shared.lodgingUnits()
                    // Фильтр здесь, а не в списке: подставлять первый объект по
                    // порядку нельзя — им запросто окажется черновик.
                    units = (resp.items ?? []).filter {
                        ($0.isActive ?? 0) == 1 && ($0.rentDaily ?? 1) == 1
                    }
                } catch {
                    // Список объектов закрыт правом «Товары», а бронь — правом
                    // «Заказы»: у администратора стойки без «Товаров» сервер
                    // ответит 403, и об этом надо сказать прямо.
                    unitsError = error.localizedDescription
                }
                if unitId == 0, let first = units.first { unitId = first.id }
                await loadPlans()
            }
            .onChange(of: unitId) { _ in
                planId = 0
                Task { await loadPlans() }
            }
            .onChange(of: from) { newFrom in
                // Выезд не может быть раньше заезда: сдвигаем на сутки вперёд.
                if LodgingFormat.iso(to) <= LodgingFormat.iso(newFrom) {
                    to = Calendar.current.date(byAdding: .day, value: 1, to: newFrom) ?? newFrom
                }
            }
            // Паритет с Android: длины — как у сервера (гость 190, телефон 32,
            // комментарий 1000); длиннее сервер молча обрезает.
            .onChange(of: guestName) { v in if v.count > 190 { guestName = String(v.prefix(190)) } }
            .onChange(of: guestPhone) { v in if v.count > 32 { guestPhone = String(v.prefix(32)) } }
            .onChange(of: comment) { v in if v.count > 1000 { comment = String(v.prefix(1000)) } }
        }
        // Гость на телефоне диктует данные: случайное смахивание листа стирало
        // имя, телефон и комментарий без вопроса. Закрыть — кнопкой «Отмена».
        .interactiveDismissDisabled(isSaving || !guestName.isEmpty || !guestPhone.isEmpty || !comment.isEmpty)
    }

    /// Сервер сравнивает дату заезда со своим «сегодня» (МСК). У телефона
    /// западнее Москвы поздним вечером выбранное «сегодня» уходило вчерашним
    /// числом и получался отказ «Эти даты уже прошли».
    private var datesInPast: Bool {
        LodgingFormat.iso(from) < LodgingFormat.todayYmd()
    }

    /// Самый ранний выезд — начало следующего за заездом дня (сервер требует
    /// выезд строго позже заезда). Начало дня — чтобы время суток не мешало.
    private var minCheckout: Date {
        let cal = LodgingFormat.gregorian
        return cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: from)) ?? from
    }

    @MainActor private func loadPlans() async {
        guard unitId > 0 else { plans = []; plansError = nil; return }
        let asked = unitId
        plansLoading = true
        plansError = nil
        // Выключенные тарифы сервер при брони игнорирует (берёт только
        // is_active = 1) — бронь молча уходила по базовой цене, а стойка была
        // уверена, что продала «С завтраком». В списке их не показываем.
        do {
            let all = try await API.shared.lodgingRatePlans(unitId: asked)
            // Объект успели сменить — тарифы прежнего не подставляем (ушёл бы чужой rate_plan_id).
            guard asked == unitId else { return }
            plans = all.filter { ($0.isActive ?? 1) == 1 }
            plansLoading = false
        } catch is CancellationError {
            if asked == unitId { plansLoading = false }
        } catch {
            guard asked == unitId else { return }
            // Круг Б: сбой — не «тарифов нет»: бронь блокируем до успешной загрузки.
            plans = []
            plansError = error.localizedDescription
            plansLoading = false
        }
    }

    @MainActor private func save() async {
        // Двойной тап «Создать бронь» создавал две брони.
        guard !isSaving else { return }
        isSaving = true
        defer { isSaving = false }
        var body: [String: Any?] = [
            "unit_id": unitId,
            "date_from": LodgingFormat.iso(from),
            "date_to": LodgingFormat.iso(to),
            "adults": adults,
            "children": children,
            "rooms": rooms,
            "guest_name": guestName,
            "guest_phone": guestPhone,
            "guest_comment": comment,
        ]
        if planId > 0 { body["rate_plan_id"] = planId }
        if await vm.createCounter(body, keys: idem) { dismiss() }
    }
}
