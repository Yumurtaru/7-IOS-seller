import Foundation

// ============================================================================
//  ЭДО: входящие УПД/УКД — routes/seller_edo.php, core/Edo.php (Edo::publicDoc,
//  Edo::detail, Edo::publicAction, Edo::receiptPreview, Edo::scan).
//
//  Продавец декодирует БЕЗ convertFromSnakeCase: имена полей — явные CodingKeys.
//  Деньги ("1220.00"), количества ("10.000") и коэффициент ("1.0000") приходят
//  строками — @LenientDecimal. Все поля необязательные: старый сервер или кривое
//  поле не роняют экран. Вложенные объекты и списки — терпимо (tol / tolList):
//  PHP отдаёт пустой словарь как [] (counts без документов), а null — вместо
//  объекта (account, map, parent, receipt, action).
// ============================================================================

/// GET /edo/state → operator.capabilities.
struct EdoCapabilities: Decodable {
    @LenientBool var cloudSign: Bool?
    enum CodingKeys: String, CodingKey { case cloudSign = "cloud_sign" }
}

/// GET /edo/state → operator.
struct EdoOperatorInfo: Decodable {
    @LenientString var code: String?
    @LenientString var title: String?
    @LenientBool var configured: Bool?
    var capabilities: EdoCapabilities?

    enum CodingKeys: String, CodingKey { case code, title, configured, capabilities }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        _code = try c.decode(LenientString.self, forKey: .code)
        _title = try c.decode(LenientString.self, forKey: .title)
        _configured = try c.decode(LenientBool.self, forKey: .configured)
        capabilities = c.tol(EdoCapabilities.self, .capabilities)
    }
}

/// Подписант ящика (Edo::publicAccount → signer). method: dss | browser | diadoc.
struct EdoSigner: Decodable {
    @LenientString var lastName: String?
    @LenientString var firstName: String?
    @LenientString var middleName: String?
    @LenientString var position: String?
    @LenientString var method: String?
    @LenientString var source: String?

    enum CodingKeys: String, CodingKey {
        case position, method, source
        case lastName = "last_name"
        case firstName = "first_name"
        case middleName = "middle_name"
    }
}

/// Подключение к оператору (Edo::publicAccount), без секретов.
struct EdoAccount: Decodable {
    @LenientInt var id: Int?
    @LenientString var status: String?
    @LenientString var orgName: String?
    @LenientString var boxTitle: String?
    @LenientString var lastSyncAt: String?
    @LenientString var lastError: String?
    @LenientString var errorCode: String?
    var signer: EdoSigner?

    enum CodingKeys: String, CodingKey {
        case id, status, signer
        case orgName = "org_name"
        case boxTitle = "box_title"
        case lastSyncAt = "last_sync_at"
        case lastError = "last_error"
        case errorCode = "error_code"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        _id = try c.decode(LenientInt.self, forKey: .id)
        _status = try c.decode(LenientString.self, forKey: .status)
        _orgName = try c.decode(LenientString.self, forKey: .orgName)
        _boxTitle = try c.decode(LenientString.self, forKey: .boxTitle)
        _lastSyncAt = try c.decode(LenientString.self, forKey: .lastSyncAt)
        _lastError = try c.decode(LenientString.self, forKey: .lastError)
        _errorCode = try c.decode(LenientString.self, forKey: .errorCode)
        signer = c.tol(EdoSigner.self, .signer)
    }
}

/// Счётчики «ждут решения» (Edo::badges).
struct EdoBadges: Decodable {
    @LenientInt var needsSign: Int?
    @LenientInt var fresh: Int?
    enum CodingKeys: String, CodingKey {
        case needsSign = "needs_sign"
        case fresh = "new"
    }
}

/// GET /api/seller/edo/state.
struct EdoState: Decodable {
    var op: EdoOperatorInfo?
    var account: EdoAccount?
    @LenientBool var isOwner: Bool?
    @LenientBool var canSign: Bool?
    var badges: EdoBadges?
    var statuses: [String: String]

    enum CodingKeys: String, CodingKey {
        case account, badges, statuses
        case op = "operator"
        case isOwner = "is_owner"
        case canSign = "can_sign"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        op = c.tol(EdoOperatorInfo.self, .op)
        account = c.tol(EdoAccount.self, .account)
        _isOwner = try c.decode(LenientBool.self, forKey: .isOwner)
        _canSign = try c.decode(LenientBool.self, forKey: .canSign)
        badges = c.tol(EdoBadges.self, .badges)
        statuses = c.tol([String: String].self, .statuses) ?? [:]
    }
}

/// Документ в списке и шапка карточки (Edo::publicDoc).
struct EdoDoc: Decodable, Identifiable {
    @LenientInt var docId: Int?
    @LenientString var source: String?
    @LenientString var kind: String?
    @LenientString var kindLabel: String?
    @LenientString var function: String?
    @LenientString var version: String?
    @LenientString var docNo: String?
    @LenientString var docDate: String?
    @LenientString var supplierInn: String?
    @LenientString var supplierKpp: String?
    @LenientString var supplierName: String?
    @LenientDecimal var totalNet: Decimal?
    @LenientDecimal var totalVat: Decimal?
    @LenientDecimal var totalGross: Decimal?
    @LenientInt var linesCount: Int?
    @LenientInt var codesCount: Int?
    @LenientString var status: String?
    @LenientString var statusLabel: String?
    @LenientString var statusNote: String?
    @LenientInt var parentId: Int?
    @LenientInt var receiptDocId: Int?
    @LenientInt var replyCode: Int?
    @LenientString var replyNote: String?
    @LenientString var signedAt: String?
    @LenientString var signedByName: String?
    @LenientString var signMethod: String?
    @LenientBool var unseen: Bool?
    @LenientString var receivedAt: String?
    @LenientString var fileName: String?

    var id: Int { docId ?? 0 }

    enum CodingKeys: String, CodingKey {
        case source, kind, function, version, status, unseen
        case docId = "id"
        case kindLabel = "kind_label"
        case docNo = "doc_no"
        case docDate = "doc_date"
        case supplierInn = "supplier_inn"
        case supplierKpp = "supplier_kpp"
        case supplierName = "supplier_name"
        case totalNet = "total_net"
        case totalVat = "total_vat"
        case totalGross = "total_gross"
        case linesCount = "lines_count"
        case codesCount = "codes_count"
        case statusLabel = "status_label"
        case statusNote = "status_note"
        case parentId = "parent_id"
        case receiptDocId = "receipt_doc_id"
        case replyCode = "reply_code"
        case replyNote = "reply_note"
        case signedAt = "signed_at"
        case signedByName = "signed_by_name"
        case signMethod = "sign_method"
        case receivedAt = "received_at"
        case fileName = "file_name"
    }
}

/// GET /api/seller/edo/documents.
struct EdoList: Decodable {
    var items: [EdoDoc]
    @LenientInt var total: Int?
    @LenientInt var page: Int?
    @LenientInt var perPage: Int?
    /// Число документов по статусам. Без документов PHP шлёт [] — пустой словарь.
    var counts: [String: Int]
    var statuses: [String: String]

    enum CodingKeys: String, CodingKey {
        case items, total, page, counts, statuses
        case perPage = "per_page"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = c.tolList(EdoDoc.self, .items)
        _total = try c.decode(LenientInt.self, forKey: .total)
        _page = try c.decode(LenientInt.self, forKey: .page)
        _perPage = try c.decode(LenientInt.self, forKey: .perPage)
        counts = c.tol([String: Int].self, .counts) ?? [:]
        statuses = c.tol([String: String].self, .statuses) ?? [:]
    }
}

/// Сопоставление строки с товаром или ингредиентом (detail → lines[].map).
struct EdoLineMap: Decodable {
    @LenientString var kind: String?
    @LenientInt var targetId: Int?
    /// Коэффициент строкой как пришёл ("12.0000") — так же уходит обратно при «Подтвердить».
    @LenientString var factor: String?
    @LenientString var by: String?
    @LenientBool var check: Bool?
    @LenientString var name: String?
    @LenientString var unit: String?
    @LenientBool var missing: Bool?

    enum CodingKeys: String, CodingKey {
        case kind, factor, by, check, name, unit, missing
        case targetId = "id"
    }
}

/// Позиция документа (detail → lines[]).
struct EdoLine: Decodable, Identifiable {
    @LenientInt var lineId: Int?
    @LenientInt var lineNo: Int?
    @LenientString var name: String?
    @LenientString var code: String?
    @LenientString var article: String?
    @LenientString var gtin: String?
    @LenientString var unit: String?
    @LenientDecimal var qty: Decimal?
    @LenientDecimal var price: Decimal?
    @LenientDecimal var amountGross: Decimal?
    @LenientString var vatRate: String?
    @LenientDecimal var qtyBefore: Decimal?
    @LenientDecimal var deltaQty: Decimal?
    @LenientDecimal var factQty: Decimal?
    var map: EdoLineMap?
    @LenientBool var skipped: Bool?
    @LenientInt var codesCount: Int?
    @LenientInt var codesScanned: Int?

    var id: Int { lineId ?? 0 }

    enum CodingKeys: String, CodingKey {
        case name, code, article, gtin, unit, qty, price, map, skipped
        case lineId = "id"
        case lineNo = "line_no"
        case amountGross = "amount_gross"
        case vatRate = "vat_rate"
        case qtyBefore = "qty_before"
        case deltaQty = "delta_qty"
        case factQty = "fact_qty"
        case codesCount = "codes_count"
        case codesScanned = "codes_scanned"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        _lineId = try c.decode(LenientInt.self, forKey: .lineId)
        _lineNo = try c.decode(LenientInt.self, forKey: .lineNo)
        _name = try c.decode(LenientString.self, forKey: .name)
        _code = try c.decode(LenientString.self, forKey: .code)
        _article = try c.decode(LenientString.self, forKey: .article)
        _gtin = try c.decode(LenientString.self, forKey: .gtin)
        _unit = try c.decode(LenientString.self, forKey: .unit)
        _qty = try c.decode(LenientDecimal.self, forKey: .qty)
        _price = try c.decode(LenientDecimal.self, forKey: .price)
        _amountGross = try c.decode(LenientDecimal.self, forKey: .amountGross)
        _vatRate = try c.decode(LenientString.self, forKey: .vatRate)
        _qtyBefore = try c.decode(LenientDecimal.self, forKey: .qtyBefore)
        _deltaQty = try c.decode(LenientDecimal.self, forKey: .deltaQty)
        _factQty = try c.decode(LenientDecimal.self, forKey: .factQty)
        map = c.tol(EdoLineMap.self, .map)
        _skipped = try c.decode(LenientBool.self, forKey: .skipped)
        _codesCount = try c.decode(LenientInt.self, forKey: .codesCount)
        _codesScanned = try c.decode(LenientInt.self, forKey: .codesScanned)
    }
}

/// Итог сверки кодов: всего, найдено, не нашлось, лишних (detail → codes, scan → summary).
struct EdoCodeSummary: Decodable, Equatable {
    @LenientInt var total: Int?
    @LenientInt var scanned: Int?
    @LenientInt var missing: Int?
    @LenientInt var extra: Int?
}

/// Ссылка на документ: исходный УПД (parent) или корректировка (children[]).
struct EdoDocRef: Decodable, Identifiable {
    @LenientInt var refId: Int?
    @LenientString var kind: String?
    @LenientString var docNo: String?
    @LenientString var docDate: String?
    @LenientString var status: String?
    @LenientString var statusLabel: String?

    var id: Int { refId ?? 0 }

    enum CodingKeys: String, CodingKey {
        case kind, status
        case refId = "id"
        case docNo = "doc_no"
        case docDate = "doc_date"
        case statusLabel = "status_label"
    }
}

/// Оформленный по документу приход (detail → receipt).
struct EdoReceiptRef: Decodable {
    @LenientInt var receiptId: Int?
    @LenientString var number: String?
    @LenientString var status: String?
    enum CodingKeys: String, CodingKey {
        case number, status
        case receiptId = "id"
    }
}

/// Ответ поставщику (Edo::publicAction). state: prepared | signing | sending | done | failed | expired | canceled.
struct EdoAction: Decodable {
    @LenientInt var actionId: Int?
    @LenientInt var docId: Int?
    @LenientString var action: String?
    @LenientString var method: String?
    @LenientString var state: String?
    @LenientString var error: String?
    @LenientString var errorCode: String?
    @LenientString var comment: String?
    @LenientString var requestedName: String?
    @LenientString var createdAt: String?
    @LenientString var doneAt: String?
    @LenientInt var expiresIn: Int?

    enum CodingKeys: String, CodingKey {
        case action, method, state, error, comment
        case actionId = "id"
        case docId = "doc_id"
        case errorCode = "error_code"
        case requestedName = "requested_name"
        case createdAt = "created_at"
        case doneAt = "done_at"
        case expiresIn = "expires_in"
    }
}

/// GET /api/seller/edo/documents/{id} — шапка (EdoDoc) + позиции, коды, действия.
struct EdoDetail: Decodable {
    let doc: EdoDoc
    var lines: [EdoLine]
    var codes: EdoCodeSummary?
    @LenientString var warnings: String?
    var parent: EdoDocRef?
    var children: [EdoDocRef]
    var receipt: EdoReceiptRef?
    var action: EdoAction?
    @LenientBool var canReply: Bool?
    @LenientString var externalUrl: String?

    enum CodingKeys: String, CodingKey {
        case lines, codes, warnings, parent, children, receipt, action
        case canReply = "can_reply"
        case externalUrl = "external_url"
    }

    init(from decoder: Decoder) throws {
        // Шапка — те же поля верхнего уровня (Edo::publicDoc), разбираем тем же декодером.
        doc = try decoder.singleValueContainer().decode(EdoDoc.self)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        lines = c.tolList(EdoLine.self, .lines)
        codes = c.tol(EdoCodeSummary.self, .codes)
        _warnings = try c.decode(LenientString.self, forKey: .warnings)
        parent = c.tol(EdoDocRef.self, .parent)
        children = c.tolList(EdoDocRef.self, .children)
        receipt = c.tol(EdoReceiptRef.self, .receipt)
        action = c.tol(EdoAction.self, .action)
        _canReply = try c.decode(LenientBool.self, forKey: .canReply)
        _externalUrl = try c.decode(LenientString.self, forKey: .externalUrl)
    }
}

/// POST /documents/{id}/reply → {action, reused} (title_b64 — только для подписи в браузере, не нужен).
struct EdoReplyAck: Decodable {
    var action: EdoAction?
    @LenientBool var reused: Bool?

    enum CodingKeys: String, CodingKey { case action, reused }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        action = c.tol(EdoAction.self, .action)
        _reused = try c.decode(LenientBool.self, forKey: .reused)
    }
}

/// GET /actions/{id} и POST /actions/{id}/cancel → {action}.
struct EdoActionEnvelope: Decodable {
    var action: EdoAction?
    enum CodingKeys: String, CodingKey { case action }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        action = c.tol(EdoAction.self, .action)
    }
}

/// POST /documents/{id}/scan.
struct EdoScanResult: Decodable {
    @LenientInt var accepted: Int?
    @LenientInt var duplicates: Int?
    var unknown: [String]
    var summary: EdoCodeSummary?

    enum CodingKeys: String, CodingKey { case accepted, duplicates, unknown, summary }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        _accepted = try c.decode(LenientInt.self, forKey: .accepted)
        _duplicates = try c.decode(LenientInt.self, forKey: .duplicates)
        unknown = c.tolList(String.self, .unknown)
        summary = c.tol(EdoCodeSummary.self, .summary)
    }
}

/// Не найденный при сверке код (code-diffs → missing[]).
struct EdoMissingCode: Decodable {
    @LenientString var cis: String?
    @LenientInt var lineNo: Int?
    enum CodingKeys: String, CodingKey {
        case cis
        case lineNo = "line_no"
    }
}

/// GET /documents/{id}/code-diffs.
struct EdoCodeDiffs: Decodable {
    var missing: [EdoMissingCode]
    var extra: [String]

    enum CodingKeys: String, CodingKey { case missing, extra }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        missing = c.tolList(EdoMissingCode.self, .missing)
        extra = c.tolList(String.self, .extra)
    }
}

/// GET /documents/{id}/receipt-preview.
struct EdoPreview: Decodable {
    @LenientDecimal var updTotal: Decimal?
    @LenientDecimal var receiptTotal: Decimal?
    @LenientDecimal var diff: Decimal?
    @LenientBool var diffBlocking: Bool?
    var skippedLines: [Int]
    var unmappedLines: [Int]
    var unconfirmedLines: [Int]
    var warnings: [String]

    enum CodingKeys: String, CodingKey {
        case diff, warnings
        case updTotal = "upd_total"
        case receiptTotal = "receipt_total"
        case diffBlocking = "diff_blocking"
        case skippedLines = "skipped_lines"
        case unmappedLines = "unmapped_lines"
        case unconfirmedLines = "unconfirmed_lines"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        _updTotal = try c.decode(LenientDecimal.self, forKey: .updTotal)
        _receiptTotal = try c.decode(LenientDecimal.self, forKey: .receiptTotal)
        _diff = try c.decode(LenientDecimal.self, forKey: .diff)
        _diffBlocking = try c.decode(LenientBool.self, forKey: .diffBlocking)
        skippedLines = c.tolList(Int.self, .skippedLines)
        unmappedLines = c.tolList(Int.self, .unmappedLines)
        unconfirmedLines = c.tolList(Int.self, .unconfirmedLines)
        warnings = c.tolList(String.self, .warnings)
    }
}

/// POST /documents/{id}/receipt.
struct EdoReceiptAck: Decodable {
    @LenientInt var stockDocumentId: Int?
    @LenientString var number: String?
    @LenientBool var posted: Bool?
    @LenientString var postError: String?
    @LenientInt var lines: Int?
    @LenientDecimal var total: Decimal?
    @LenientInt var codesSent: Int?

    enum CodingKeys: String, CodingKey {
        case number, posted, lines, total
        case stockDocumentId = "stock_document_id"
        case postError = "post_error"
        case codesSent = "codes_sent"
    }
}

/// POST /documents/{id}/automap.
struct EdoAutomapResult: Decodable {
    @LenientInt var mapped: Int?
    @LenientInt var left: Int?
}

/// Подсказка товара для строки (candidates → items[]).
struct EdoCandidate: Decodable, Identifiable {
    @LenientString var kind: String?
    @LenientInt var targetId: Int?
    @LenientString var name: String?
    @LenientString var unit: String?
    @LenientString var article: String?
    @LenientString var barcode: String?
    @LenientInt var score: Int?

    var id: String { (kind ?? "") + ":" + String(targetId ?? 0) }

    enum CodingKeys: String, CodingKey {
        case kind, name, unit, article, barcode, score
        case targetId = "id"
    }
}

struct EdoCandidates: Decodable {
    var items: [EdoCandidate]
    enum CodingKeys: String, CodingKey { case items }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = c.tolList(EdoCandidate.self, .items)
    }
}

/// POST /edo/sync → {events, docs, error, badges}.
struct EdoSyncResult: Decodable {
    @LenientInt var docs: Int?
    @LenientString var error: String?
    var badges: EdoBadges?

    enum CodingKeys: String, CodingKey { case docs, error, badges }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        _docs = try c.decode(LenientInt.self, forKey: .docs)
        _error = try c.decode(LenientString.self, forKey: .error)
        badges = c.tol(EdoBadges.self, .badges)
    }
}
