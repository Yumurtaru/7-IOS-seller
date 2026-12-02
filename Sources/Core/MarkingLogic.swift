import Foundation

// ============================================================================
//  «Честный ЗНАК» (круг В, п. 8): чистая логика без экранов и сети.
//   1. scanCode — что сканер DataMatrix отдаёт на проверку (полный код маркировки)
//   2. подписи: вердикты, сроки, короткий код, даты «дд.мм.гггг»
//  Сервер (core/Crpt.php normalizeCis) сам чистит код: префикс символики, скобки,
//  разделители GS, криптохвост. Поэтому код уходит КАК ПРОЧИТАН, с разделителями
//  GS (U+001D) внутри: по ним сервер точно отрезает криптохвост.
//  Тексты — те же, что в кабинете (seller-marking.js) и на Android.
// ============================================================================

enum MarkingLogic {
    /// Длиннее кода маркировки с криптоподписью не бывает; больше — мусор.
    static let maxRawLength = 300
    /// Сколько проверенных кодов держим в списке экрана (как кабинет).
    static let keepChecked = 300

    // ── Сканер ───────────────────────────────────────────────────────────────

    /// Код маркировки из чтения DataMatrix: без пробелов по краям, без префикса символики
    /// («]d2», «]C1», «]Q3») и без ведущего GS (так некоторые камеры передают FNC1).
    /// Разделители GS ВНУТРИ кода сохраняются. nil — это не код маркировки GS1
    /// (не печатные ASCII или длина вне 18–300), чтение игнорируем и сканируем дальше.
    static func scanCode(_ raw: String) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        s = stripSymbologyPrefix(s)
        var scalars = Array(s.unicodeScalars)
        while let first = scalars.first, first.value == 0x1D { scalars.removeFirst() }
        while let last = scalars.last, last.value == 0x1D || last.value == 0x20 { scalars.removeLast() }
        guard !scalars.isEmpty, scalars.count <= maxRawLength else { return nil }
        var plain = String.UnicodeScalarView()
        for c in scalars {
            if c.value == 0x1D { continue }
            // Только печатные ASCII: иное — ошибка чтения.
            guard c.value >= 0x21 && c.value <= 0x7E else { return nil }
            plain.append(c)
        }
        let p = String(plain)
        guard isMarking(p) else { return nil }
        var out = String.UnicodeScalarView()
        out.append(contentsOf: scalars)
        return String(out)
    }

    /// Правдоподобный код: печатные ASCII (проверено выше) и длина 18–300: сервер сначала отрезает криптохвост (normalizeCis), и только потом проверяет 18–74 (cisPlausible), поэтому полный код с хвостом длиннее 74.
    /// Разбор («01»+GTIN+«21», криптохвост) — на сервере: код пачки сигарет (29 знаков, начало с GTIN)
    /// и иные форматы не отбрасываем.
    static func isMarking(_ plain: String) -> Bool {
        let n = plain.utf8.count
        return n >= 18 && n <= 300
    }

    /// Префикс символики AIM: «]» + буква + цифра в начале.
    private static func stripSymbologyPrefix(_ s: String) -> String {
        let u = Array(s.unicodeScalars)
        guard u.count >= 3, u[0].value == 0x5D else { return s }
        let letter = u[1].value
        let isLetter = (letter >= 65 && letter <= 90) || (letter >= 97 && letter <= 122)
        let isDigit = u[2].value >= 48 && u[2].value <= 57
        guard isLetter && isDigit else { return s }
        var rest = String.UnicodeScalarView()
        for c in u[3...] { rest.append(c) }
        return String(rest)
    }

    // ── Подписи ──────────────────────────────────────────────────────────────

    /// Код коротко: 16 знаков…8 знаков (как в кабинете).
    static func shortCis(_ cis: String) -> String {
        var kept = String.UnicodeScalarView()
        for c in cis.unicodeScalars where c.value >= 0x20 { kept.append(c) }
        let clean = String(kept)
        guard clean.count > 26 else { return clean }
        return String(clean.prefix(16)) + "…" + String(clean.suffix(8))
    }

    /// «2026-12-02» (или «2026-12-02 10:00:00») → «02.12.2026»; иное — как есть.
    static func dmy(_ s: String?) -> String {
        guard let s, s.count >= 10 else { return s ?? "" }
        let a = Array(s)
        guard a[4] == "-", a[7] == "-" else { return s }
        return String(a[8...9]) + "." + String(a[5...6]) + "." + String(a[0...3])
    }

    /// Счётчики вердиктов над списком — имена как в кабинете.
    static func verdictCountName(_ verdict: String) -> String {
        switch verdict {
        case "ok": return "годны"
        case "soon": return "срок скоро"
        case "expired": return "просрочены"
        case "foreign": return "чужие"
        case "retired": return "выбыли"
        case "ontap": return "на кране"
        case "blocked": return "заблокированы"
        case "not_found": return "не найдены"
        case "invalid": return "не коды"
        case "error": return "не проверены"
        case "other": return "внимание"
        default: return verdict
        }
    }

    /// Вид бейджа счётчика (как в кабинете): ok, warn, info, danger.
    static func verdictCountKind(_ verdict: String) -> String {
        switch verdict {
        case "ok": return "ok"
        case "soon", "other", "error": return "warn"
        case "ontap": return "info"
        default: return "danger"
        }
    }

    /// Порядок счётчиков: по первому появлению в списке (сверху — свежие).
    static func counts(_ verdicts: [String]) -> [(verdict: String, count: Int)] {
        var order: [String] = []
        var n: [String: Int] = [:]
        for v in verdicts {
            if n[v] == nil { order.append(v) }
            n[v, default: 0] += 1
        }
        return order.map { (verdict: $0, count: n[$0] ?? 0) }
    }

    /// Новые результаты — наверх, прежняя строка того же кода убирается, не больше keepChecked.
    static func merge<T>(_ fresh: [T], into list: [T], key: (T) -> String) -> [T] {
        var out = list
        for item in fresh {
            let k = key(item)
            out.removeAll { key($0) == k }
            out.insert(item, at: 0)
        }
        return Array(out.prefix(keepChecked))
    }

    /// Срок кеги после вскрытия: «ещё N дн.» / «сегодня» / «просрочена».
    static func kegDaysLeft(_ days: Int?) -> String? {
        guard let d = days else { return nil }
        if d < 0 { return "просрочена" }
        if d == 0 { return "сегодня" }
        return "ещё \(d) дн."
    }

    /// Срок подтверждения подключения кеги (confirm_state).
    static func dueLabel(_ state: String?) -> String? {
        switch state {
        case "overdue": return "просрочено"
        case "today": return "сегодня последний день"
        case "soon": return "до завтра"
        default: return nil
        }
    }

    static func plural(_ n: Int, _ one: String, _ few: String, _ many: String) -> String {
        let m100 = abs(n) % 100, m10 = abs(n) % 10
        if m100 >= 11 && m100 <= 14 { return many }
        if m10 == 1 { return one }
        if m10 >= 2 && m10 <= 4 { return few }
        return many
    }

    /// Строка «Продано X л · осталось Y из Z л» (строки сервера «0.000» — как есть, без float).
    static func kegVolumeLine(sold: String?, left: String?, volume: String?) -> String? {
        let s = trimLiters(sold)
        if let v = volume, !v.isEmpty {
            return "Продано \(s) л · осталось \(trimLiters(left)) из \(trimLiters(v)) л"
        }
        if let d = Decimal(string: sold ?? ""), d > 0 {
            return "Продано \(s) л · номинал кеги не указан в карточке товара"
        }
        return nil
    }

    /// Литры кеги кончились (left_l ≤ 0) — подсветить.
    static func kegEmpty(left: String?, volume: String?) -> Bool {
        guard volume != nil, let l = Decimal(string: left ?? "") else { return false }
        return l <= 0
    }

    /// «12.500» → «12,5»; «0.000» → «0». Только отображение: значение строкой сервера.
    static func trimLiters(_ s: String?) -> String {
        guard var t = s?.trimmingCharacters(in: .whitespaces), !t.isEmpty else { return "0" }
        if t.contains(".") {
            while t.hasSuffix("0") { t.removeLast() }
            if t.hasSuffix(".") { t.removeLast() }
        }
        return t.replacingOccurrences(of: ".", with: ",")
    }
}
