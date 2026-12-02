import Foundation

// ============================================================================
//  Круг В: «Меркурий (ВСД)» — подписи, сроки гашения, объёмы, тело гашения.
//  Зеркало веба (seller/assets/js/seller-vetis.js) и сервера (core/VetisWork.php).
//  Тексты — общие с Android (kD_seller_texts.md, раздел «Меркурий»).
// ============================================================================

/// Окраска чипа/строки.
enum VetisTone { case ok, warn, bad, neutral }

/// Заметка над списком (подключение, сроки).
struct VetisNote: Identifiable {
    let id: String
    let tone: VetisTone
    let text: String
}

/// ВСД одной накладной (ключ ТТН сервера). Порядок — как в ответе (по сроку гашения).
struct VetisTtnGroup: Identifiable {
    let id: String
    var docs: [VetisDoc]
    /// Можно гасить сейчас (can_clear).
    var clearable: [VetisDoc] { docs.filter { $0.canClear } }
    /// Можно оприходовать (нет прихода, не возвращено, не аннулировано).
    var receiptable: [VetisDoc] { docs.filter { VetisLogic.receiptAllowed($0) } }
}

/// Причина несоответствия: код сервера и подпись.
struct VetisReason: Identifiable {
    let code: String
    let title: String
    var id: String { code }
}

/// Тело POST /api/seller/vetis/docs/clear.
struct VetisClearRequest {
    /// accept_all | partial | return_all
    var mode: String
    var docIds: [Int]
    /// «Погасить всю ТТН»: подтверждение, что все doc_ids из одной накладной.
    var ttnKey: String? = nil
    /// Частично: doc_id → фактически принятый объём строкой («12.5»).
    var accepted: [Int: String] = [:]
    var reasonCode: String? = nil
    var description: String? = nil
    var supplierNotified = false
    var deliveryAt: Date? = nil

    var body: [String: Any?] {
        var b: [String: Any?] = ["mode": mode, "doc_ids": docIds]
        if let k = ttnKey, !k.isEmpty { b["ttn_key"] = k }
        if !accepted.isEmpty {
            var items: [String: String] = [:]
            for (k, v) in accepted { items[String(k)] = v }
            b["items"] = items
        }
        if mode != "accept_all" {
            if let r = reasonCode, !r.isEmpty { b["reason_code"] = r }
            if let d = description?.trimmingCharacters(in: .whitespacesAndNewlines), !d.isEmpty {
                b["description"] = String(d.prefix(900))
            }
            b["supplier_notified"] = supplierNotified
        }
        if let at = deliveryAt { b["delivery_at"] = VetisLogic.iso(at) }
        return b
    }
}

enum VetisLogic {
    static let cabinetPath = "/seller/vetis.php"
    static var cabinetURL: URL? { URL(string: API.base + cabinetPath) }
    static let cabinetHint = "Откроется кабинет в браузере — войдите, если попросит."

    /// Причины несоответствия (акт, приказ № 862) — коды сервера, подписи веба.
    static let reasons: [VetisReason] = [
        VetisReason(code: "volume", title: "Недовес: фактически пришло меньше, чем в ВСД"),
        VetisReason(code: "damage", title: "Повреждена упаковка или продукция"),
        VetisReason(code: "quality", title: "Качество не соответствует требованиям"),
        VetisReason(code: "temp", title: "Нарушен температурный режим"),
        VetisReason(code: "expiry", title: "Мал остаточный срок годности"),
        VetisReason(code: "refuse", title: "Отказ от партии"),
        VetisReason(code: "other", title: "Другая причина"),
    ]

    // ── Объёмы ───────────────────────────────────────────────────────────────

    private static let volFormatter: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.groupingSeparator = "\u{202F}"
        f.decimalSeparator = ","
        f.minimumFractionDigits = 0
        f.maximumFractionDigits = 4
        f.locale = Locale(identifier: "ru_RU")
        return f
    }()

    /// «12,5», «1 250», «—» без объёма. До 4 знаков (масштаб сервера 10^4).
    static func vol(_ v: Decimal?) -> String {
        guard let v else { return "—" }
        return volFormatter.string(from: v as NSDecimalNumber) ?? "\(v)"
    }

    static func volUnit(_ v: Decimal?, _ unit: String?) -> String {
        let u = (unit ?? "").trimmingCharacters(in: .whitespaces)
        return u.isEmpty ? vol(v) : "\(vol(v)) \(u)"
    }

    /// Ввод объёма: цифры, «,» или «.», до 4 знаков после запятой. nil — не число.
    static func parseVolume(_ s: String) -> Decimal? { Money.strict(s, maxFraction: 4) }

    /// Строка объёма для сервера: без пробелов, с точкой («12.5»).
    static func volumeOut(_ s: String) -> String {
        s.replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "\u{00A0}", with: "")
            .replacingOccurrences(of: "\u{202F}", with: "")
            .replacingOccurrences(of: ",", with: ".")
    }

    /// Проверка «Принято частично»: nil — можно отправлять, иначе текст ошибки.
    static func partialError(_ text: String, volume: Decimal?) -> String? {
        let limit = vol(volume)
        guard let a = parseVolume(text), a > 0, let v = volume, a < v else {
            return "Укажите принятый объём: больше нуля и меньше \(limit)"
        }
        return nil
    }

    /// «Будет возвращено: 2,5 кг» — подсказка под полем «Фактически принято».
    static func returnHint(_ text: String, volume: Decimal?, unit: String?) -> String? {
        guard let a = parseVolume(text), a > 0, let v = volume, a < v else { return nil }
        return "Будет возвращено: \(volUnit(v - a, unit))"
    }

    // ── Подписи состояний ────────────────────────────────────────────────────

    /// Чип состояния ВСД (как в вебе). nil — чипа нет (ждёт гашения).
    static func stateChip(_ d: VetisDoc) -> (text: String, tone: VetisTone)? {
        switch d.opState {
        case "queued", "processing": return ("отправляется в ВетИС…", .warn)
        case "error": return ("ошибка", .bad)
        case "done":
            switch d.decision {
            case "accept_all": return ("принят полностью", .ok)
            case "partial": return ("принят частично", .ok)
            case "return_all": return ("возвращён поставщику", .ok)
            default: return ("погашен", .ok)
            }
        case "elsewhere": return ("погашен в другой системе", .neutral)
        default: break
        }
        if d.status == "WITHDRAWN" { return ("аннулирован", .bad) }
        return nil
    }

    /// Статус ВСД в Меркурии.
    static func docStatus(_ s: String?) -> String {
        switch s {
        case "CONFIRMED": return "Оформлен"
        case "WITHDRAWN": return "Аннулирован"
        case "UTILIZED": return "Погашен"
        case "FINALIZED": return "Закрыт"
        case nil, "": return "—"
        default: return s ?? "—"
        }
    }

    /// Вид операции с ВетИС (журнал карточки).
    static func opKind(_ s: String?) -> String {
        switch s {
        case "clear": return "Гашение"
        case "list", "changes": return "Загрузка ВСД"
        case "stock": return "Складской журнал"
        case "resolve", "utilize": return "Списание"
        case "probe", "check": return "Проверка связи"
        default: return s ?? "Операция"
        }
    }

    static func opStatus(_ s: String?) -> (text: String, tone: VetisTone) {
        switch s {
        case "new": return ("в очереди", .warn)
        case "sent": return ("отправлено, ждём ответ", .warn)
        case "completed": return ("выполнено", .ok)
        case "skipped": return ("пропущено", .neutral)
        case "rejected": return ("отклонено ВетИС", .bad)
        case "failed": return ("ошибка", .bad)
        default: return (s ?? "—", .neutral)
        }
    }

    /// Объём строки: после частичного гашения — «принято 8 из 10».
    static func volumeLine(_ d: VetisDoc) -> String {
        if d.opState == "done" && d.decision == "partial" {
            return "принято \(vol(d.acceptedVolume)) из \(volUnit(d.volume, d.unit))"
        }
        return volUnit(d.volume, d.unit)
    }

    /// «ТТН 12 № 345 от 2 декабря» / «без ТТН».
    static func ttnTitle(_ t: VetisTtn?) -> String {
        guard let t, let n = t.number?.trimmingCharacters(in: .whitespaces), !n.isEmpty else { return "без ТТН" }
        let series = (t.series ?? "").trimmingCharacters(in: .whitespaces)
        var s = "ТТН " + (series.isEmpty ? "" : series + " ") + "№ " + n
        if let d = t.date, !d.isEmpty { s += " от " + dmy(d) }
        return s
    }

    /// «ТТН № 345» / «без ТТН» — для вопроса «Погасить всю ТТН?».
    static func ttnShort(_ t: VetisTtn?) -> String {
        guard let n = t?.number?.trimmingCharacters(in: .whitespaces), !n.isEmpty else { return "без ТТН" }
        return "ТТН № \(n)"
    }

    /// «2026-12-02…» → «02.12.2026» (календарный день как есть, без перевода поясов).
    static func dmy(_ ymd: String) -> String {
        let p = ymd.prefix(10).split(separator: "-")
        guard p.count == 3 else { return ymd }
        return "\(p[2]).\(p[1]).\(p[0])"
    }

    /// Дата без времени (производство, годен до): берём календарный день «Y-m-d»
    /// как есть — иначе полночь по Москве в Калининграде показывалась прошлым днём.
    static func day(_ iso: String?) -> String {
        guard let s = iso, s.count >= 10 else { return "" }
        return DateFmt.day(String(s.prefix(10)))
    }

    // ── Срок гашения ─────────────────────────────────────────────────────────

    /// «осталось 3 ч 12 мин» / «просрочен на 40 мин». now — время сервера (с поправкой часов).
    static func deadline(_ iso: String?, now: Date) -> (text: String, tone: VetisTone)? {
        guard let date = DateFmt.parse(iso) else { return nil }
        let s = Int(date.timeIntervalSince(now))
        let a = abs(s), h = a / 3600, m = (a % 3600) / 60
        let t = (h > 0 ? "\(h) ч " : "") + "\(m) мин"
        if s < 0 { return ("просрочен на \(t)", .bad) }
        let tone: VetisTone = s < 7200 ? .bad : (s < 21600 ? .warn : .ok)
        return ("осталось \(t)", tone)
    }

    /// Поправка часов телефона по server_time ответа (секунды; nil — не разобрали).
    static func skew(serverTime: String?, at local: Date = Date()) -> TimeInterval? {
        guard let d = DateFmt.parse(serverTime) else { return nil }
        let k = d.timeIntervalSince(local)
        return abs(k) < 86400 * 2 ? k : nil
    }

    // ── Группы и правила ─────────────────────────────────────────────────────

    /// Группировка по накладной с сохранением порядка ответа.
    static func groups(_ docs: [VetisDoc]) -> [VetisTtnGroup] {
        var order: [String] = []
        var map: [String: [VetisDoc]] = [:]
        for d in docs {
            let k = (d.ttn?.key ?? "").isEmpty ? "doc-\(d.id)" : (d.ttn?.key ?? "")
            if map[k] == nil { order.append(k); map[k] = [] }
            map[k]?.append(d)
        }
        return order.map { VetisTtnGroup(id: $0, docs: map[$0] ?? []) }
    }

    /// Ключ ТТН годится для «Погасить всю ТТН» (сервер требует 40 hex).
    static func isTtnKey(_ k: String?) -> Bool {
        guard let k, k.count == 40 else { return false }
        return k.unicodeScalars.allSatisfy { (48...57).contains($0.value) || (97...102).contains($0.value) }
    }

    /// Приход из ВСД: нет прихода, партия не возвращена целиком, ВСД не аннулирован.
    static func receiptAllowed(_ d: VetisDoc) -> Bool {
        d.receiptDocId == nil && d.decision != "return_all" && d.status != "WITHDRAWN"
    }

    /// Список для подтверждения: «Говядина — 12,5 кг» (до 12 строк).
    static func docList(_ docs: [VetisDoc]) -> String {
        var lines = docs.prefix(12).map { "\($0.productName ?? "Продукция") — \(volUnit($0.volume, $0.unit))" }
        if docs.count > 12 { lines.append("… и ещё \(docs.count - 12)") }
        return lines.joined(separator: "\n")
    }

    // ── Итоги и ошибки ───────────────────────────────────────────────────────

    /// Итог гашения (как summarize веба). isError — хотя бы один ВСД не погашен.
    static func summarize(_ r: VetisClearResult, okWord: String) -> (text: String, isError: Bool) {
        let items = r.items
        let bad = items.filter { $0.isFailure }
        let done = items.filter { $0.state == "done" }.count
        if items.isEmpty { return ("Сервер не вернул результат — обновите список", true) }
        if bad.isEmpty && done == items.count { return ("\(okWord): \(done). ВетИС принял документы.", false) }
        if bad.isEmpty {
            return ("Отправлено в ВетИС: \(items.count) (готово \(done)). Результат появится в списке через несколько секунд.", false)
        }
        let first = bad[0].message.isEmpty ? "ВетИС не принял документ" : bad[0].message
        return ("Не получилось: \(bad.count) из \(items.count). \(first)", true)
    }

    /// Обрыв связи или 5xx: запрос мог дойти — исход неизвестен.
    static func isAmbiguous(_ error: Error) -> Bool {
        if let e = error as? APIError {
            switch e {
            case .network, .timeout: return true
            case .http(let c): return c >= 500
            default: return false
            }
        }
        if let e = error as? APIDetailedError { return e.status >= 500 }
        return error is URLError
    }

    static let ambiguousClear = "Связь прервалась — гашение могло уйти в ВетИС. Обновили список: проверьте статус перед повтором."
    static let ambiguousReceipt = "Связь прервалась — приход мог создаться. Повтор безопасен: второй черновик по тем же ВСД сервер не создаст."

    /// 403 — нет права «Склад».
    static func isForbidden(_ error: Error) -> Bool {
        (error as? APIDetailedError)?.status == 403
    }

    /// Текст ошибки для экрана: сервер старый (нет раздела), модуль не включён, остальное — как есть.
    static func errorText(_ error: Error) -> String {
        if let e = error as? APIDetailedError {
            if API.isNoRoute(error) || (e.status == 404 && e.code == nil && e.serverError == nil) {
                return "Раздел «Меркурий» появится после обновления сайта."
            }
            if e.status == 503 && (e.message.contains("migrate") || e.message.contains("Таблицы")) {
                return "Меркурий на сервере ещё не включён — напишите в поддержку Yumurta."
            }
            if e.status == 403 {
                return "Раздел «Меркурий» доступен с правом «Остатки и склады» — обратитесь к владельцу"
            }
        }
        return API.userText(error)
    }

    /// Заметки над списком — подключение, синхронизация, сроки (как баннер веба).
    static func notes(_ st: VetisState) -> [VetisNote] {
        let c = st.connection
        var out: [VetisNote] = []
        let lastErr = (c.lastError ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let tail = lastErr.isEmpty ? "" : " \(lastErr)"
        switch c.status {
        case "error":
            out.append(VetisNote(id: "conn", tone: .bad, text: "Связь с ВетИС не работает.\(tail) Проверьте подключение в веб-кабинете."))
        case "needs_review":
            out.append(VetisNote(id: "conn", tone: .warn, text: "Подключение требует повторной проверки.\(tail) Гашение и загрузка остановлены до проверки в веб-кабинете."))
        case "draft":
            out.append(VetisNote(id: "conn", tone: .warn, text: "Подключение не проверено: загрузка и гашение включатся после проверки связи в веб-кабинете."))
        default: break
        }
        if !st.cronAlive {
            out.append(VetisNote(id: "cron", tone: .warn, text: "Фоновая синхронизация сейчас не отвечает — документы обновляются только по кнопке «Обновить из Меркурия»."))
        }
        let cnt = st.counts
        if cnt.overdue > 0 {
            out.append(VetisNote(id: "overdue", tone: .bad, text: "Срок гашения вышел у \(cnt.overdue) ВСД. Погасите их как можно скорее."))
        } else if cnt.soon > 0 {
            out.append(VetisNote(id: "soon", tone: .warn, text: "Меньше 6 часов до конца срока гашения у \(cnt.soon) ВСД."))
        }
        if c.status != "draft" && !st.enterprises.contains(where: { $0.syncEnabled }) {
            out.append(VetisNote(id: "ent", tone: .warn, text: "Не выбрана площадка для загрузки ВСД — отметьте её в веб-кабинете (Меркурий → Подключение)."))
        }
        return out
    }

    // ── Даты для сервера ─────────────────────────────────────────────────────

    private static let isoOut: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    /// Время доставки для delivery_at: ISO 8601 (UTC, «Z») — сервер читает strtotime.
    static func iso(_ d: Date) -> String { isoOut.string(from: d) }
}
