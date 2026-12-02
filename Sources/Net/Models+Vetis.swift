import Foundation

// ============================================================================
//  Круг В: «Меркурий (ВСД)» — модели ответов routes/seller_vetis.php
//  (core/VetisWork.php: docOut, listDocs, counts, requestClear, createReceipt;
//  core/Vetis.php: connectionPublic, enterprises). Формат кабинета {ok, data, error}.
//  Объёмы — строки decimal («12.500»), время — ISO 8601 с поясом, даты ТТН — «Y-m-d».
//  Разбор терпимый: одно поле не того типа не роняет ни строку, ни список —
//  строка ВСД с мусором просто выпадает из списка, остальные видны.
// ============================================================================

/// Элемент списка, который не разобрался, — nil (выпадает), а не ошибка всего ответа.
struct VetisLossy<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}

fileprivate extension KeyedDecodingContainer {
    func vtStr(_ k: Key) -> String? {
        if let s = try? decodeIfPresent(String.self, forKey: k) { return s }
        if let i = try? decodeIfPresent(Int.self, forKey: k) { return String(i) }
        if let d = try? decodeIfPresent(Double.self, forKey: k) { return String(d) }
        return nil
    }
    func vtInt(_ k: Key) -> Int? { (try? decode(LenientInt.self, forKey: k))?.wrappedValue }
    func vtBool(_ k: Key) -> Bool? { (try? decode(LenientBool.self, forKey: k))?.wrappedValue }
    func vtDec(_ k: Key) -> Decimal? { (try? decode(LenientDecimal.self, forKey: k))?.wrappedValue }
    func vtObj<T: Decodable>(_ t: T.Type, _ k: Key) -> T? { try? decodeIfPresent(T.self, forKey: k) }
    func vtList<T: Decodable>(_ t: T.Type, _ k: Key) -> [T] {
        (try? decodeIfPresent([VetisLossy<T>].self, forKey: k))?.compactMap { $0.value } ?? []
    }
}

/// Счётчики: ждут гашения, с ошибками, просрочено, меньше 6 часов, погашено сегодня, ждут автогашения.
struct VetisCounts: Decodable {
    var pending = 0
    var errors = 0
    var overdue = 0
    var soon = 0
    var clearedToday = 0
    var autoWait = 0

    init() {}

    enum CodingKeys: String, CodingKey {
        case pending, errors, overdue, soon
        case clearedToday = "cleared_today"
        case autoWait = "auto_wait"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        pending = c.vtInt(.pending) ?? 0
        errors = c.vtInt(.errors) ?? 0
        overdue = c.vtInt(.overdue) ?? 0
        soon = c.vtInt(.soon) ?? 0
        clearedToday = c.vtInt(.clearedToday) ?? 0
        autoWait = c.vtInt(.autoWait) ?? 0
    }
}

/// Подключение (секреты сервер отдаёт маской — их не читаем). status: none | draft | connected | error | needs_review | disabled.
struct VetisConnection: Decodable {
    var configured = false
    var status = "none"
    var mode: String?
    var beName: String?
    var lastError: String?

    init() {}

    enum CodingKeys: String, CodingKey {
        case configured, status, mode
        case beName = "be_name"
        case lastError = "last_error"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        configured = c.vtBool(.configured) ?? false
        status = c.vtStr(.status) ?? "none"
        mode = c.vtStr(.mode)
        beName = c.vtStr(.beName)
        lastError = c.vtStr(.lastError)
    }
}

/// Площадка Меркурия (кафе, магазин, склад).
struct VetisEnterprise: Decodable, Identifiable {
    var id = 0
    var name: String?
    var address: String?
    var syncEnabled = false
    var lastSyncAt: String?
    var lastError: String?

    enum CodingKeys: String, CodingKey {
        case id, name, address
        case syncEnabled = "sync_enabled"
        case lastSyncAt = "last_sync_at"
        case lastError = "last_error"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.vtInt(.id) ?? 0
        name = c.vtStr(.name)
        address = c.vtStr(.address)
        syncEnabled = c.vtBool(.syncEnabled) ?? false
        lastSyncAt = c.vtStr(.lastSyncAt)
        lastError = c.vtStr(.lastError)
    }
}

/// GET /api/seller/vetis/state — сводка раздела.
struct VetisState: Decodable {
    var connection = VetisConnection()
    var isOwner = false
    var enterprises: [VetisEnterprise] = []
    var counts = VetisCounts()
    var cronAlive = true
    var serverTime: String?

    enum CodingKeys: String, CodingKey {
        case connection, enterprises, counts
        case isOwner = "is_owner"
        case cronAlive = "cron_alive"
        case serverTime = "server_time"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        connection = c.vtObj(VetisConnection.self, .connection) ?? VetisConnection()
        isOwner = c.vtBool(.isOwner) ?? false
        enterprises = c.vtList(VetisEnterprise.self, .enterprises)
        counts = c.vtObj(VetisCounts.self, .counts) ?? VetisCounts()
        cronAlive = c.vtBool(.cronAlive) ?? true
        serverTime = c.vtStr(.serverTime)
    }
}

/// Поставщик ВСД (хозсубъект и площадка-отправитель).
struct VetisSupplierRef: Decodable {
    var guid: String?
    var name: String?
    var site: String?

    enum CodingKeys: String, CodingKey { case guid, name, site }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guid = c.vtStr(.guid)
        name = c.vtStr(.name)
        site = c.vtStr(.site)
    }
}

/// ТТН: key — 40 hex (группировка и «Погасить всю ТТН»), date — «Y-m-d».
struct VetisTtn: Decodable {
    var key: String?
    var series: String?
    var number: String?
    var date: String?

    enum CodingKeys: String, CodingKey { case key, series, number, date }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = c.vtStr(.key)
        series = c.vtStr(.series)
        number = c.vtStr(.number)
        date = c.vtStr(.date)
    }
}

/// Операция с ВетИС (журнал карточки ВСД).
struct VetisOp: Decodable, Identifiable {
    var id = 0
    var kind: String?
    var status: String?
    var errorText: String?
    var source: String?
    var userName: String?
    var createdAt: String?
    var doneAt: String?

    enum CodingKeys: String, CodingKey {
        case id, kind, status, source
        case errorText = "error_text"
        case userName = "user_name"
        case createdAt = "created_at"
        case doneAt = "done_at"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.vtInt(.id) ?? 0
        kind = c.vtStr(.kind)
        status = c.vtStr(.status)
        errorText = c.vtStr(.errorText)
        source = c.vtStr(.source)
        userName = c.vtStr(.userName)
        createdAt = c.vtStr(.createdAt)
        doneAt = c.vtStr(.doneAt)
    }
}

/// Сопоставление позиции ВСД с товаром/ингредиентом (factor — сколько единиц товара в единице ВСД).
struct VetisMapping: Decodable {
    var factor: Decimal?
    var targetName: String?
    var targetUnit: String?

    enum CodingKeys: String, CodingKey { case factor, target }
    enum TargetKeys: String, CodingKey { case name, unit }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        factor = c.vtDec(.factor)
        if let t = try? c.nestedContainer(keyedBy: TargetKeys.self, forKey: .target) {
            targetName = t.vtStr(.name)
            targetUnit = t.vtStr(.unit)
        }
    }
}

/// ВСД: строка списка (docOut) и карточка (docDetail: + ops, mapping; raw_xml не читаем).
struct VetisDoc: Decodable, Identifiable {
    var id = 0
    var uuid: String?
    /// Статус в Меркурии: CONFIRMED (оформлен) | WITHDRAWN | UTILIZED | FINALIZED …
    var status: String?
    /// Наша работа с ВСД: none | queued | processing | error | done | elsewhere.
    var opState: String?
    var supplier: VetisSupplierRef?
    var productName: String?
    var volume: Decimal?
    var unit: String?
    var prodDate: String?
    var expDate: String?
    var batchId: String?
    var ttn: VetisTtn?
    var vehicleNumber: String?
    var transshipment = false
    var confirmedAt: String?
    var deadlineAt: String?
    var overdue = false
    var autoAt: String?
    /// accept_all | partial | return_all (после гашения).
    var decision: String?
    var acceptedVolume: Decimal?
    var returnedVolume: Decimal?
    var returnVsdUuid: String?
    var clearedAt: String?
    var clearedBy: String?
    var lastError: String?
    var errorCount = 0
    var receiptDocId: Int?
    var canClear = false
    var mapped = false
    // Только карточка.
    var ops: [VetisOp] = []
    var mapping: VetisMapping?

    enum CodingKeys: String, CodingKey {
        case id, uuid, status, supplier, volume, unit, ttn, transshipment, overdue, decision, mapped, ops, mapping
        case opState = "op_state"
        case productName = "product_name"
        case prodDate = "prod_date"
        case expDate = "exp_date"
        case batchId = "batch_id"
        case vehicleNumber = "vehicle_number"
        case confirmedAt = "confirmed_at"
        case deadlineAt = "deadline_at"
        case autoAt = "auto_at"
        case acceptedVolume = "accepted_volume"
        case returnedVolume = "returned_volume"
        case returnVsdUuid = "return_vsd_uuid"
        case clearedAt = "cleared_at"
        case clearedBy = "cleared_by"
        case lastError = "last_error"
        case errorCount = "error_count"
        case receiptDocId = "receipt_doc_id"
        case canClear = "can_clear"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let i = c.vtInt(.id), i > 0 else {
            throw DecodingError.dataCorruptedError(forKey: .id, in: c, debugDescription: "ВСД без id")
        }
        id = i
        uuid = c.vtStr(.uuid)
        status = c.vtStr(.status)
        opState = c.vtStr(.opState)
        supplier = c.vtObj(VetisSupplierRef.self, .supplier)
        productName = c.vtStr(.productName)
        volume = c.vtDec(.volume)
        unit = c.vtStr(.unit)
        prodDate = c.vtStr(.prodDate)
        expDate = c.vtStr(.expDate)
        batchId = c.vtStr(.batchId)
        ttn = c.vtObj(VetisTtn.self, .ttn)
        vehicleNumber = c.vtStr(.vehicleNumber)
        transshipment = c.vtBool(.transshipment) ?? false
        confirmedAt = c.vtStr(.confirmedAt)
        deadlineAt = c.vtStr(.deadlineAt)
        overdue = c.vtBool(.overdue) ?? false
        autoAt = c.vtStr(.autoAt)
        decision = c.vtStr(.decision)
        acceptedVolume = c.vtDec(.acceptedVolume)
        returnedVolume = c.vtDec(.returnedVolume)
        returnVsdUuid = c.vtStr(.returnVsdUuid)
        clearedAt = c.vtStr(.clearedAt)
        clearedBy = c.vtStr(.clearedBy)
        lastError = c.vtStr(.lastError)
        errorCount = c.vtInt(.errorCount) ?? 0
        let r = c.vtInt(.receiptDocId)
        receiptDocId = (r ?? 0) > 0 ? r : nil
        canClear = c.vtBool(.canClear) ?? false
        mapped = c.vtBool(.mapped) ?? false
        ops = c.vtList(VetisOp.self, .ops)
        mapping = c.vtObj(VetisMapping.self, .mapping)
    }

    /// Заявка гашения ушла в ВетИС, ответа ещё нет.
    var isSending: Bool { opState == "queued" || opState == "processing" }
}

/// GET /api/seller/vetis/docs — страница списка.
struct VetisDocsPage: Decodable {
    var items: [VetisDoc] = []
    var total = 0
    var counts: VetisCounts?
    var serverTime: String?

    enum CodingKeys: String, CodingKey {
        case items, total, counts
        case serverTime = "server_time"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = c.vtList(VetisDoc.self, .items)
        total = c.vtInt(.total) ?? items.count
        counts = c.vtObj(VetisCounts.self, .counts)
        serverTime = c.vtStr(.serverTime)
    }
}

/// Итог по одному ВСД: state queued | done | skipped | error; ok=false — не принято.
struct VetisClearItem: Decodable {
    var docId = 0
    var ok = false
    var state = "error"
    var message = ""

    enum CodingKeys: String, CodingKey {
        case ok, state, message
        case docId = "doc_id"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        docId = c.vtInt(.docId) ?? 0
        ok = c.vtBool(.ok) ?? false
        state = c.vtStr(.state) ?? "error"
        message = c.vtStr(.message) ?? ""
    }

    /// Не получилось: ошибка или пропуск (уже погашен, аннулирован, перегрузка ТС…).
    var isFailure: Bool { state == "error" || (state == "skipped" && !ok) }
}

/// POST /api/seller/vetis/docs/clear.
struct VetisClearResult: Decodable {
    var items: [VetisClearItem] = []
    var counts: VetisCounts?

    enum CodingKeys: String, CodingKey { case items, counts }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = c.vtList(VetisClearItem.self, .items)
        counts = c.vtObj(VetisCounts.self, .counts)
    }
}

/// POST /api/seller/vetis/docs/receipt — черновик прихода.
struct VetisReceiptResult: Decodable {
    var docId = 0
    var lines = 0
    /// Причины пропуска ВСД («Приход по этому ВСД уже создан…», «ВСД аннулирован»…).
    var skipped: [String] = []
    var unmapped: [String] = []

    enum CodingKeys: String, CodingKey { case lines, skipped, unmapped; case docId = "doc_id" }
    enum SkipKeys: String, CodingKey { case reason }

    private struct Skip: Decodable {
        let reason: String?
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: SkipKeys.self)
            reason = c.vtStr(.reason)
        }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        docId = c.vtInt(.docId) ?? 0
        lines = c.vtInt(.lines) ?? 0
        skipped = c.vtList(Skip.self, .skipped).compactMap { $0.reason }
        unmapped = c.vtList(String.self, .unmapped)
    }
}

/// POST /api/seller/vetis/sync — «Обновить из Меркурия».
struct VetisSyncResult: Decodable {
    var queued = 0
    var done = 0
    var counts: VetisCounts?

    enum CodingKeys: String, CodingKey { case queued, done, counts }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        queued = c.vtInt(.queued) ?? 0
        done = c.vtInt(.done) ?? 0
        counts = c.vtObj(VetisCounts.self, .counts)
    }
}
