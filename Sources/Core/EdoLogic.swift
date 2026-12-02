import Foundation

// ============================================================================
//  ЭДО входящие: чистая логика без экранов (коды маркировки, очередь сверки,
//  можно ли подписать с телефона, подписи). Сервер — core/Edo.php, core/UpdXml.php.
// ============================================================================

enum EdoLogic {
    /// Ключ сверки — как UpdXml::codeKey на сервере: без управляющих символов (GS), пробелов и скобок.
    static func codeKey(_ raw: String) -> String {
        var kept = String.UnicodeScalarView()
        for c in raw.unicodeScalars {
            if c.value < 0x20 || c.value == 0x7F { continue }
            if CharacterSet.whitespacesAndNewlines.contains(c) { continue }
            if c == "(" || c == ")" { continue }
            kept.append(c)
        }
        return String(kept)
    }

    /// Код как прочитан сканером → что отправить на сверку. Сервер ищет по ключу без GS,
    /// но префикс символики AIM («]d2», «]C1», «]Q3») он не убирает — снимаем его здесь.
    /// GS внутри кода оставляем: лишний код сервер сохраняет как есть.
    /// nil — не код маркировки (короче 16 знаков после чистки или длиннее 300 — сервер такое отбросит).
    static func cleanCode(_ raw: String) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // Ведущий FNC1 бывает символом GS — сам по себе он не мешает, но перед AIM-префиксом мешает.
        while let first = s.unicodeScalars.first, first.value == 0x1D {
            s = String(String.UnicodeScalarView(s.unicodeScalars.dropFirst()))
        }
        let u = Array(s.unicodeScalars)
        if u.count >= 3, u[0] == "]" {
            let l = u[1].value
            let isLetter = (l >= 65 && l <= 90) || (l >= 97 && l <= 122)
            let isDigit = u[2].value >= 48 && u[2].value <= 57
            if isLetter && isDigit {
                var rest = String.UnicodeScalarView()
                for c in u[3...] { rest.append(c) }
                s = String(rest)
            }
        }
        let key = codeKey(s)
        guard key.count >= 16, key.count <= 300 else { return nil }
        return s
    }

    // ── Подпись с телефона ──────────────────────────────────────────────────

    /// Можно ли ответить поставщику прямо с телефона (только облачная подпись).
    enum SignAvailability: Equatable {
        /// Документ не ждёт ответа (подписан, отклонён, из файла) — кнопок ответа нет.
        case notApplicable
        /// Можно: облачная подпись, подтверждение в приложении оператора.
        case ok
        /// У сотрудника нет права «Проведение документов».
        case noRight
        /// Оператор не умеет облачную подпись или основной способ — в браузере (КриптоПро).
        case notCloud
        /// Не заполнен подписант (фамилия, имя, должность) — сервер откажет в «принять»; «отказать» подписанта не требует.
        case noSigner
    }

    static func signAvailability(canReply: Bool, canSign: Bool, cloudSign: Bool,
                                 signer: EdoSigner?) -> SignAvailability {
        guard canReply else { return .notApplicable }
        guard canSign else { return .noRight }
        let method = (signer?.method ?? "").trimmingCharacters(in: .whitespaces)
        // Пустой способ — подписант ещё не сохранён (по умолчанию сервер ставит dss).
        guard cloudSign, method.isEmpty || method == "dss" else { return .notCloud }
        func filled(_ s: String?) -> Bool { !(s ?? "").trimmingCharacters(in: .whitespaces).isEmpty }
        guard filled(signer?.lastName), filled(signer?.firstName), filled(signer?.position) else { return .noSigner }
        return .ok
    }

    static func signHint(_ a: SignAvailability) -> String? {
        switch a {
        case .notApplicable, .ok: return nil
        case .noRight: return "Подписывать документы может владелец или сотрудник с правом «Проведение документов»"
        case .notCloud: return "На телефоне можно подписать только облачной подписью. Основной способ подписи — в браузере: подпишите в кабинете или в Диадоке."
        case .noSigner: return "Чтобы принять, сначала укажите подписанта (ФИО и должность) в кабинете: ЭДО → Подключение. Отказать можно и так."
        }
    }

    /// Ответ ещё в работе (ждём подтверждения на телефоне или отправку).
    static func isActive(_ state: String?) -> Bool {
        ["prepared", "signing", "sending"].contains(state ?? "")
    }

    /// Ответ закончился (дальше опрашивать нечего).
    static func isFinal(_ state: String?) -> Bool {
        ["done", "failed", "expired", "canceled"].contains(state ?? "")
    }

    static func actionLabel(_ action: String?) -> String {
        switch action ?? "" {
        case "accept": return "принять"
        case "discrepancy": return "принять с расхождениями"
        case "reject": return "отказать"
        case "refine": return "уточнение"
        default: return "ответ"
        }
    }

    /// Строка «Принят 01.12.2026 14:05, Иванов · облачная подпись».
    static func replyLabel(_ code: Int?) -> String {
        switch code ?? 0 {
        case 1: return "Принят"
        case 2: return "Принят с расхождениями"
        case 3: return "Отказано"
        default: return "Ответ"
        }
    }

    static func signMethodLabel(_ m: String?) -> String {
        switch m ?? "" {
        case "dss": return " · облачная подпись"
        case "browser": return " · подпись в браузере"
        case "external": return " · подписано у оператора"
        default: return ""
        }
    }

    // ── Подписи ─────────────────────────────────────────────────────────────

    /// «2026-12-01» → «01.12.2026». Иное — как есть, пусто — «—».
    static func dateRu(_ s: String?) -> String {
        guard let s = s?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return "—" }
        let parts = s.prefix(10).split(separator: "-")
        guard parts.count == 3, parts[0].count == 4 else { return s }
        if parts[0] == "0000" { return "—" }
        return String(parts[2]) + "." + String(parts[1]) + "." + String(parts[0])
    }

    /// «УПД № 123 от 01.12.2026».
    static func title(kindLabel: String?, docNo: String?, docDate: String?) -> String {
        let k = (kindLabel ?? "").isEmpty ? "УПД" : (kindLabel ?? "УПД")
        let n = (docNo ?? "").isEmpty ? "—" : (docNo ?? "—")
        return k + " № " + n + " от " + dateRu(docDate)
    }

    /// Количество без лишних нулей: 10.000 → «10», 1.500 → «1,5».
    static func qty(_ v: Decimal?) -> String {
        guard var v = v else { return "—" }
        var r = Decimal()
        NSDecimalRound(&r, &v, 3, .plain)
        var s = NSDecimalNumber(decimal: r).stringValue
        if s.contains(".") {
            while s.hasSuffix("0") { s.removeLast() }
            if s.hasSuffix(".") { s.removeLast() }
        }
        return s.replacingOccurrences(of: ".", with: ",")
    }

    /// Коэффициент сервера «12.0000» → «12», «0.5000» → «0,5»; не число — как есть.
    static func factorText(_ s: String?) -> String {
        guard let s, let d = Decimal(string: s) else { return s ?? "1" }
        return qty(d)
    }

    /// Коэффициент из поля ввода → строка для сервера (точка, до 4 знаков, > 0). nil — не годится.
    static func factorInput(_ text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        guard !t.isEmpty, t.range(of: #"^\d{1,6}(\.\d{1,4})?$"#, options: .regularExpression) != nil,
              let d = Decimal(string: t), d > 0 else { return nil }
        return t
    }

    static func mapByLabel(_ by: String?) -> String {
        switch by ?? "" {
        case "memory": return "из памяти"
        case "barcode": return "по штрихкоду"
        case "article": return "по артикулу"
        case "name": return "по названию"
        case "manual": return "вручную"
        default: return ""
        }
    }

    /// «Всего в документе: N · найдено: N · не нашлось: N · лишних: N».
    static func summaryText(_ s: EdoCodeSummary?) -> String {
        "Всего в документе: \(s?.total ?? 0) · найдено: \(s?.scanned ?? 0) · не нашлось: \(s?.missing ?? 0) · лишних: \(s?.extra ?? 0)"
    }

    static func receiptDoneText(_ a: EdoReceiptAck) -> String {
        if a.posted == true {
            let n = a.lines ?? 0
            return "Приход " + (a.number ?? "") + " проведён: " + RuPlural.count(n, "позиция", "позиции", "позиций")
                + ", " + Money.rub(a.total)
        }
        if let e = a.postError, !e.isEmpty { return e }
        return "Приход сохранён черновиком"
    }

    // ── Очередь сверки кодов ─────────────────────────────────────────────────

    /// Очередь отправки сканов: камера читает один и тот же код много раз подряд — на сервер
    /// он уходит один раз за сеанс; не ушедшее (обрыв) возвращается в начало и уходит повтором.
    struct ScanQueue {
        private(set) var pending: [String] = []
        private var seen: Set<String> = []

        enum AddResult: Equatable { case queued, repeated, invalid }

        init() {}

        mutating func add(_ raw: String) -> AddResult {
            guard let code = EdoLogic.cleanCode(raw) else { return .invalid }
            let key = EdoLogic.codeKey(code)
            if seen.contains(key) { return .repeated }
            seen.insert(key)
            pending.append(code)
            return .queued
        }

        /// Забрать пачку (сервер принимает до 2000, веб шлёт по 500).
        mutating func take(max: Int = 500) -> [String] {
            let n = Swift.min(max, pending.count)
            let batch = Array(pending.prefix(n))
            pending.removeFirst(n)
            return batch
        }

        /// Пачка не ушла — вернуть в начало очереди.
        mutating func putBack(_ batch: [String]) {
            pending.insert(contentsOf: batch, at: 0)
        }

        /// «Сбросить сверку»: забыть, что уже отправлялось.
        mutating func reset() {
            pending = []
            seen = []
        }

        var isEmpty: Bool { pending.isEmpty }
    }
}
