import Foundation
import SwiftUI

// ── Деньги: единый форматтер ₽ (пробел-разделитель тысяч, без хвостовых нулей) ──
enum Money {
    private static let formatter: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.groupingSeparator = "\u{00A0}"   // неразрывный пробел: сумма не рвётся на две строки
        f.decimalSeparator = ","
        f.minimumFractionDigits = 0
        f.maximumFractionDigits = 0
        f.locale = Locale(identifier: "ru_RU")
        return f
    }()
    /// С копейками — всегда две цифры («12,50»).
    private static let fracFormatter: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.groupingSeparator = "\u{00A0}"
        f.decimalSeparator = ","
        f.minimumFractionDigits = 2
        f.maximumFractionDigits = 2
        f.locale = Locale(identifier: "ru_RU")
        return f
    }()

    /// «1 250 ₽» (целые без копеек), «12,50 ₽» (копейки — две цифры), «−250 ₽» (минус U+2212).
    static func rub(_ v: Decimal?) -> String {
        var src = v ?? 0
        var cents = Decimal()
        NSDecimalRound(&cents, &src, 2, .plain)
        let neg = cents < 0
        var mag = neg ? -cents : cents
        var whole = Decimal()
        NSDecimalRound(&whole, &mag, 0, .down)
        let f = (whole == mag) ? formatter : fracFormatter
        let s = f.string(from: mag as NSDecimalNumber) ?? "0"
        return (neg ? "\u{2212}" : "") + s + "\u{00A0}₽"
    }

    /// Сумма со знаком для истории кошелька: +1 000 ₽ / −250 ₽.
    static func signed(_ v: Decimal?) -> String {
        let value = v ?? 0
        return (value >= 0 ? "+" : "") + rub(value)
    }

    /// Строгий разбор числа из поля ввода. Decimal(string:) читает только
    /// начало строки: «1 500» давало 1, «12,5» на чужой раскладке — 12, а
    /// мусор молча превращался в 0. Пробелы (в т.ч. неразрывные) убираем,
    /// запятую считаем точкой, всё остальное — ошибка (nil).
    static func strict(_ s: String, maxFraction: Int = 2) -> Decimal? {
        let t = s.replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "\u{00A0}", with: "")
            .replacingOccurrences(of: "\u{202F}", with: "")
            .replacingOccurrences(of: ",", with: ".")
        // Проверка без регулярного выражения: strict() зовётся из body форм по
        // нескольку раз на строку (правка состава, закупка, приёмка), и сборка
        // regex на каждом нажатии клавиши тормозила ввод. Правило то же:
        // цифры, затем необязательно точка и от 1 до maxFraction цифр.
        func digits(_ part: Substring) -> Bool {
            !part.isEmpty && part.unicodeScalars.allSatisfy { $0.value >= 48 && $0.value <= 57 }
        }
        let parts = t.split(separator: ".", omittingEmptySubsequences: false)
        guard !t.isEmpty, parts.count <= 2, digits(parts[0]) else { return nil }
        if parts.count == 2 {
            guard digits(parts[1]), parts[1].count <= maxFraction else { return nil }
        }
        return Decimal(string: t)
    }
}

// ── Даты сервера: "Y-m-d H:i:s" и "Y-m-d" ────────────────────────────────────
enum DateFmt {
    private static let serverDateTime: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "Europe/Moscow")   // время сервера — МСК
        return f
    }()
    private static let serverDate: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "Europe/Moscow")
        return f
    }()
    /// Дата БЕЗ времени — это календарный день, а не момент: читаем и пишем её
    /// в часовом поясе устройства. Иначе «2026-07-02» в Калининграде показывалось
    /// как 1 июля, а дата из DatePicker в Новосибирске уходила на сервер днём раньше.
    private static let calendarDate: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone.autoupdatingCurrent
        return f
    }()

    /// 71-SI-1: «0000-00-00 [00:00:00]» (пустая дата MySQL) — не дата.
    static func isZeroDate(_ s: String) -> Bool { s.hasPrefix("0000-") }

    static func parse(_ s: String?) -> Date? {
        guard let s = s?.trimmingCharacters(in: .whitespaces), !s.isEmpty, !isZeroDate(s) else { return nil }
        if let d = serverDateTime.date(from: s) ?? calendarDate.date(from: s) { return d }
        // ISO: «2026-07-02T14:05:00+03:00» / «…Z» — момент с поясом; без пояса — время сервера (МСК).
        if s.count > 10, s.contains("T") {
            if let d = isoFull.date(from: s) ?? isoFrac.date(from: s) { return d }
            let t = String(s.prefix(19)).replacingOccurrences(of: "T", with: " ")
            return serverDateTime.date(from: t)
        }
        return nil
    }
    private static let isoFull: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()
    private static let isoFrac: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    // Форматтеры вывода создаются один раз: раньше — новый DateFormatter на
    // каждую строку списка при каждой перерисовке (заметно при прокрутке).
    private static func outFormatter(_ locale: String, _ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: locale)
        f.timeZone = TimeZone.autoupdatingCurrent   // как раньше: пояс устройства
        f.dateFormat = format
        return f
    }
    private static let shortOut = outFormatter("ru_RU", "d MMM, HH:mm")
    private static let dayOut = outFormatter("ru_RU", "d MMMM")
    // Дата другого года — с годом: срок годности «до 2 июля» в 2027-м и заказ
    // прошлого декабря без года читались как даты этого года.
    private static let shortYearOut = outFormatter("ru_RU", "d MMM yyyy, HH:mm")
    private static let dayYearOut = outFormatter("ru_RU", "d MMMM yyyy")
    private static let timeOut = outFormatter("en_US_POSIX", "HH:mm")   // всегда 24 часа, без «AM/PM»

    private static func isThisYear(_ date: Date) -> Bool {
        let cal = Calendar.current
        return cal.component(.year, from: date) == cal.component(.year, from: Date())
    }

    /// "2 июл, 14:05" в локали устройства; другой год — "2 июл 2025, 14:05".
    static func short(_ s: String?) -> String {
        guard let date = parse(s) else { return (s.map(isZeroDate) ?? false) ? "" : (s ?? "") }
        return (isThisYear(date) ? shortOut : shortYearOut).string(from: date)
    }

    /// Время ПРЕДЗАКАЗА («Ко времени»): сайт (S2, 2026-11) пишет его по часам ГОРОДА заведения —
    /// показываем как есть, без перевода из Москвы в пояс телефона (иначе в Екатеринбурге «к 14:00»
    /// превращалось в «16:00»). Читаем и выводим в одном поясе — устройства. Формат — как у short.
    static func wall(_ s: String?) -> String {
        guard let s = s, !s.isEmpty, !isZeroDate(s) else { return "" }
        let t = s.count == 16 ? s + ":00" : s
        guard let date = wallDateTime.date(from: t) else { return short(s) }
        return (isThisYear(date) ? shortOut : shortYearOut).string(from: date)
    }
    private static let wallDateTime: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone.autoupdatingCurrent
        return f
    }()

    // ── Сроки акций и промокодов ────────────────────────────────────────────────
    // Сервер (PromoEngine::periodOk) считает «…00:00:00» и «…23:59:59» границей ДНЯ
    // по дате города, а не моментом по МСК: такие значения не переводим по поясу.

    /// Значение оканчивается на « 00:00:00» или « 23:59:59» (граница дня).
    static func isDayBoundary(_ s: String?) -> Bool {
        guard let t = s?.trimmingCharacters(in: .whitespaces), t.count >= 19 else { return false }
        return t.hasSuffix(" 00:00:00") || t.hasSuffix(" 23:59:59")
    }

    /// Разбор срока акции/промокода: граница дня — как есть (часы устройства), остальное — МСК → телефон.
    static func parsePeriod(_ s: String?) -> Date? {
        if isDayBoundary(s), let t = s?.trimmingCharacters(in: .whitespaces),
           let d = wallDateTime.date(from: t) { return d }
        return parse(s)
    }

    /// Как short(), но граница дня показывается без сдвига по поясу.
    static func shortPeriod(_ s: String?) -> String {
        guard isDayBoundary(s), let d = parsePeriod(s) else { return short(s) }
        return (isThisYear(d) ? shortOut : shortYearOut).string(from: d)
    }

    /// Строка для сервера: 00:00 → «…00:00:00», 23:59 → «…23:59:59» по часам устройства
    /// без перевода; прочее время — по Москве.
    static func stampPeriod(_ d: Date) -> String {
        let c = Calendar.current.dateComponents([.hour, .minute], from: d)
        let h = c.hour ?? -1, m = c.minute ?? -1
        if h == 0 && m == 0 {
            return wallDateTime.string(from: Calendar.current.startOfDay(for: d))
        }
        if h == 23 && m == 59 {
            let day = ymd(d)
            return "\(day) 23:59:59"
        }
        return serverDateTime.string(from: d)
    }

    // ── Сроки ПРОМОКОДОВ ────────────────────────────────────────────────────────
    // Сервер хранит срок кода моментом по МСК и проверяет `expires_at > NOW()`; дата без
    // времени → 23:59:59 МСК, строка с явным смещением переводится в МСК. Границы дня
    // у кодов нет (она только у акций). Показываем в поясе ЗАВЕДЕНИЯ, шлём с явным смещением.

    /// Срок кода для списка: момент (МСК/ISO) → «d MMM, HH:mm» по часам заведения.
    static func shortShop(_ s: String?) -> String {
        guard let date = parse(s) else { return short(s) }
        let f = DateFormatter()
        f.locale = Locale(identifier: "ru_RU")
        f.timeZone = ShopTime.current
        f.dateFormat = isThisYear(date) ? "d MMM, HH:mm" : "d MMM yyyy, HH:mm"
        return f.string(from: date)
    }

    /// Момент → Date, у которого «стенные» часы устройства равны часам заведения
    /// (для DatePicker, который показывает время в поясе устройства).
    static func shopWall(_ date: Date) -> Date {
        var shopCal = Calendar(identifier: .gregorian)
        shopCal.timeZone = ShopTime.current
        let c = shopCal.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        return Calendar.current.date(from: c) ?? date
    }

    /// Обратно: выбранные в DatePicker «стенные» часы — это часы заведения; строка для сервера
    /// «yyyy-MM-dd'T'HH:mm:ss±HH:MM». 23:59 → …:59, иначе секунды 00.
    static func stampShop(_ wall: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: wall)
        var shopCal = Calendar(identifier: .gregorian)
        shopCal.timeZone = ShopTime.current
        var dc = c
        dc.second = (c.hour == 23 && c.minute == 59) ? 59 : 0
        let moment = shopCal.date(from: dc) ?? wall
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = ShopTime.current
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ssXXX"
        return f.string(from: moment)
    }

    /// "2 июля" для дат без времени; другой год — "2 июля 2027".
    static func day(_ s: String?) -> String {
        guard let date = parse(s) else { return (s.map(isZeroDate) ?? false) ? "" : (s ?? "") }
        return (isThisYear(date) ? dayOut : dayYearOut).string(from: date)
    }

    /// "28 декабря" всегда без года — для подписей оси графика (14 дней через
    /// Новый год с годом не помещались бы в узкие подписи).
    static func dayMonth(_ s: String?) -> String {
        guard let date = parse(s) else { return (s.map(isZeroDate) ?? false) ? "" : (s ?? "") }
        return dayOut.string(from: date)
    }

    static func time(_ s: String?) -> String {
        guard let date = parse(s) else {
            // time_start слота приходит как "10:00:00" — обрезаем секунды
            if let s = s, isZeroDate(s) { return "" }
            if let s = s, s.count >= 5 { return String(s.prefix(5)) }
            return s ?? ""
        }
        return timeOut.string(from: date)
    }

    /// "yyyy-MM-dd" календарного дня устройства (DatePicker, неделя слотов, срок годности).
    static func ymd(_ date: Date) -> String { calendarDate.string(from: date) }
    /// "yyyy-MM-dd" по Москве — для фильтров по времени сервера (created_at в МСК),
    /// например «сегодня» в продажах кассы; так же считает приложение на Android.
    static func ymdMoscow(_ date: Date) -> String { serverDate.string(from: date) }
    private static let docDateOutFmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd'T'HH:mm"
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "Europe/Moscow")   // сервер читает doc_date по своим часам (МСК)
        return f
    }()
    /// А1328: дата-время документа склада для doc_date — "yyyy-MM-dd'T'HH:mm" по часам сервера (МСК).
    static func docDateOut(_ date: Date) -> String { docDateOutFmt.string(from: date) }
}

// ── Статусы заказов: подписи, цвета, машина переходов (зеркало routes/seller.php) ──
enum OrderStatuses {
    static let all = ["new", "accepted", "preparing", "ready", "in_delivery", "done", "cancelled"]

    /// Тип организации: shop | cafe | service. Коды статусов у всех одинаковые,
    /// а называются они по-разному: кафе готовит, магазин собирает, салон
    /// начинает работу. Кнопка «Готовить» в барбершопе выглядела ошибкой.
    /// Значение проставляет Session при разборе /api/seller/me — здесь простая
    /// статическая переменная, потому что Session изолирован @MainActor,
    /// а эти функции зовутся из разных мест.
    static var shopType: String = "shop"

    /// Допустимые переходы — точная копия $allowed на сервере. Сервер валидирует,
    /// клиент лишь не показывает лишних кнопок.
    static let transitions: [String: [String]] = [
        "new":         ["accepted", "cancelled"],
        "accepted":    ["preparing", "cancelled"],
        "preparing":   ["ready", "cancelled"],
        "ready":       ["in_delivery", "done"],
        "in_delivery": ["done"],
    ]

    /// Отмена с причиной (/cancel) запрещена на done/cancelled/in_delivery — как на сервере.
    /// П-25: статусов ровно 7 — незнакомый код (новый сервер) отменять не даём:
    /// раньше «всё, кроме done/cancelled/in_delivery» включало и неизвестные.
    static func canCancel(_ status: String?) -> Bool {
        guard let s = status else { return false }
        return ["new", "accepted", "preparing", "ready"].contains(s)
    }

    static func next(_ status: String?) -> [String] {
        (transitions[status ?? ""] ?? []).filter { $0 != "cancelled" }   // отмена — отдельной кнопкой
    }

    /// Как называется состояние заказа.
    static func label(_ s: String?) -> String {
        // А64: у жилья свои подписи (как status_title сервера); бронь идёт
        // new → accepted → done, шагов доставки у неё нет.
        if shopType == "lodging", let l = lodgingLabel(s) { return l }
        switch s {
        case "new": return "Новый"
        case "accepted": return "Принят"
        case "preparing":
            switch shopType {
            case "cafe":    return "Готовится"
            case "service": return "В работе"
            default:        return "Собирается"
            }
        case "ready":
            switch shopType {
            case "cafe":    return "Готов"
            case "service": return "Выполнена"
            default:        return "Собран"
            }
        case "in_delivery": return "В пути"
        case "done": return "Выполнен"
        case "cancelled": return "Отменён"
        default: return s ?? "—"
        }
    }

    /// А64: подписи статусов заказа-брони жилья — те же, что status_title сервера.
    static func lodgingLabel(_ s: String?) -> String? {
        switch s {
        case "new": return "Бронь создана"
        case "accepted": return "Подтверждена"
        case "done": return "Завершена"
        case "cancelled": return "Отменена"
        default: return nil
        }
    }

    /// Подпись кнопки, которая переводит заказ в это состояние.
    static func actionLabel(_ s: String) -> String {
        switch s {
        case "accepted": return "Принять"
        case "preparing":
            switch shopType {
            case "cafe":    return "Готовить"
            case "service": return "Начать"
            default:        return "Собирать"
            }
        case "ready":
            switch shopType {
            case "cafe":    return "Готов"
            case "service": return "Выполнена"
            default:        return "Собран"
            }
        case "in_delivery": return "Передать курьеру"
        // Паритет с Android: кнопка — глагол. «Выполнен» у услуг шло сразу после
        // кнопки «Выполнена» (ready) — две почти одинаковые кнопки подряд.
        case "done": return "Завершить"
        default: return label(s)
        }
    }

    /// Подпись фильтра в списке заказов (множественное число).
    static func filterLabel(_ s: String) -> String {
        switch s {
        case "preparing":
            switch shopType {
            case "cafe":    return "Готовятся"
            case "service": return "В работе"
            default:        return "Собираются"
            }
        case "ready":
            switch shopType {
            case "cafe":    return "Готовы"
            case "service": return "Выполнены"
            default:        return "Собраны"
            }
        default: return label(s)
        }
    }

    static func color(_ s: String?) -> Color {
        switch s {
        case "new": return Brand.accent
        case "accepted": return Brand.amber
        case "preparing": return .orange
        case "ready": return Brand.green
        case "in_delivery": return .blue
        case "done": return Brand.muted
        case "cancelled": return Brand.red
        default: return Brand.muted
        }
    }
}

enum PaymentLabels {
    static func type(_ s: String?) -> String {
        switch s {
        case "cash": return "Наличные"
        case "card_courier": return "Карта курьеру"
        case "sbp": return "СБП"
        case "online_card": return "Картой онлайн"
        case "card_online": return "Картой онлайн"
        // Заказы кассы/киоска (оплата на станции: cash / card / sbp / mixed) —
        // в списке и карточке заказа стояло голое «card» / «mixed».
        case "card": return "Карта"
        case "mixed": return "Смешанная"
        default: return s ?? "—"
        }
    }
    /// Способ оплаты ЗАКАЗА с учётом способа получения. Касса пишет оплату картой
    /// на месте тем же payment_type = card_courier, и заказ «В зале», оплаченный
    /// картой на кассе, подписывался «Карта курьеру». Курьер есть только у доставки.
    static func type(_ s: String?, delivery: String?) -> String {
        if s == "card_courier" && delivery != "delivery" { return "Карта" }
        return type(s)
    }
    static func status(_ s: String?) -> String {
        switch s {
        case "paid": return "Оплачен"
        case "pending": return "Ожидает оплаты"
        case "refunded": return "Возврат"
        // К-18: заказ кафе, наличные за который везёт курьер.
        case "awaiting_courier_cash": return "Наличные у курьера"
        default: return s ?? ""
        }
    }
    static func delivery(_ s: String?) -> String {
        switch s {
        case "delivery": return "Доставка"
        case "pickup": return "Самовывоз"
        // Заказ в зале (станция кафе, киоск): раньше показывалось «dine_in».
        case "dine_in": return "В зале"
        default: return s ?? "—"
        }
    }
}

enum WalletLabels {
    static func type(_ s: String?) -> String {
        switch s {
        case "topup": return "Пополнение"
        case "commission": return "Комиссия"
        case "service_fee_received": return "Сервисный сбор"
        case "service_fee_shop_pays": return "Сервисный сбор (магазин)"
        case "subscription": return "Тариф / абонплата"
        case "promo": return "Продвижение"
        default: return s ?? "Операция"
        }
    }
    static func method(_ s: String?) -> String {
        switch s {
        case "card_online": return "Картой онлайн"
        case "sbp": return "СБП"
        case "bank_transfer": return "Банковский перевод"
        default: return s ?? "—"
        }
    }
}

enum ReturnLabels {
    static func status(_ s: String?) -> String {
        switch s {
        case "pending": return "Ожидает"
        case "approved": return "Одобрен"
        case "rejected": return "Отклонён"
        case "refunded": return "Возвращён"
        // closed = деньги покупателю фактически выплачены (продавец подтвердил
        // выплату или они отданы из ящика на кассе). «Закрыт» об этом молчал.
        case "closed": return "Деньги выплачены"
        default: return s ?? "—"
        }
    }
    /// Причина возврата (reason_code из белого списка сервера). Раньше в карточке
    /// продавец видел «changed_mind» — как на Android, подписываем по-русски.
    static func reason(_ s: String?) -> String {
        switch s {
        case "wrong_item": return "Привезли не то"
        case "bad_quality": return "Плохое качество"
        case "not_delivered": return "Не доставили"
        case "changed_mind": return "Передумал"
        case "other": return "Другое"
        default: return s ?? "—"
        }
    }
    static func color(_ s: String?) -> Color {
        switch s {
        case "pending": return Brand.amber
        case "approved", "refunded", "closed": return Brand.green
        case "rejected": return Brand.red
        default: return Brand.muted
        }
    }
}

/// Число со словом в нужной форме: RuPlural.count(5, "день", "дня", "дней") → «5 дней».
/// Раньше счётчики писались с одной формой: «истекает через 1 дн.», «из 21 позиций».
enum RuPlural {
    static func word(_ n: Int, _ one: String, _ few: String, _ many: String) -> String {
        let n100 = abs(n) % 100, n10 = abs(n) % 10
        if (11...14).contains(n100) { return many }
        if n10 == 1 { return one }
        if (2...4).contains(n10) { return few }
        return many
    }

    static func count(_ n: Int, _ one: String, _ few: String, _ many: String) -> String {
        "\(n) " + word(n, one, few, many)
    }
}

/// Непустые строки через разделитель: `joinedNonEmpty([a, b], separator: " · ")`.
/// Отдельная функция вместо цепочки `[a, b].compactMap { $0 }.filter { … }`:
/// на Xcode 26 такие цепочки упирались в лимит проверки типов и роняли сборку
/// («unable to type-check this expression in reasonable time», сборка 74).
func joinedNonEmpty(_ parts: [String?], separator: String) -> String {
    var out: [String] = []
    for p in parts {
        guard let s = p, !s.isEmpty else { continue }
        out.append(s)
    }
    return out.joined(separator: separator)
}

// ── Телефон в поле ввода (волна А107) ──
/// Как маска телефона на сайте (auth.js, org-auth.js, checkout.js) и Android (core/Format.kt
/// fixPhoneInput). Человек начинает номер с «+7», а дальше по привычке набирает 8 или 7:
/// «+7 8928 000-00-00», «+78928…», «+7 7928…». Выходит 12 цифр — сервер (normalizePhone,
/// core/helpers.php) такой номер не понимает: «Неверный логин или пароль». У мобильного номера
/// (дальше 9) лишнюю цифру убираем прямо в поле. Всё прочее не трогаем: почту (есть буква или @),
/// «8928…», «7928…», «+7928…», «928…», пробелы, скобки, дефисы — сервер приводит их сам.
enum PhoneInput {
    static func fix(_ s: String) -> String {
        if s.contains(where: { $0.isLetter || $0 == "@" }) { return s }
        let d = Array(s.filter { $0.isASCII && $0.isNumber })
        guard d.count == 12, d[0] == "7", d[1] == "7" || d[1] == "8", d[2] == "9" else { return s }
        var chars = Array(s)
        var seen = 0
        var idx = -1
        for (i, c) in chars.enumerated() where c.isASCII && c.isNumber {
            seen += 1
            if seen == 2 { idx = i; break }
        }
        guard idx >= 0 else { return s }
        chars.remove(at: idx)
        // «+7 8 928…» → «+7  928…»: двойной пробел на месте цифры — один.
        if idx > 0, idx < chars.count, chars[idx - 1] == " ", chars[idx] == " " { chars.remove(at: idx) }
        return String(chars)
    }
}

extension Binding where Value == String {
    /// Поле телефона: лишняя 8/7 после «+7» убирается при вводе и вставке (PhoneInput.fix).
    var phoneInput: Binding<String> {
        Binding(get: { wrappedValue }, set: { wrappedValue = PhoneInput.fix($0) })
    }
}
