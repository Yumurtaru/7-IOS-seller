import Foundation

// ============================================================================
//  Черновик НОВОГО товара (паритет с Android: SavedStateHandle в
//  ProductEditScreen). Телефон выгрузил приложение, пока продавец был в
//  другом приложении, — при следующем «Новый товар» форма возвращается
//  заполненной, а не пустой.
//
//  Хранится в UserDefaults отдельно для пары «аккаунт + организация»: черновик
//  одной точки не всплывает в другой. Пишется при уходе приложения в фон, при
//  закрытии экрана без явного «Закрыть» и перед каждой попыткой создания;
//  стирается после создания товара и по «Закрыть».
// ============================================================================

struct ProductDraft: Codable, Equatable {
    var name = ""
    var descriptionText = ""
    var categoryId: Int?
    var type = "product"
    var price = ""
    var priceOld = ""
    var unit = ""
    var weight = ""
    var article = ""
    var barcode = ""
    var tags: [String] = []
    var allergens: [String] = []
    var calories = ""
    var proteins = ""
    var fats = ""
    var carbs = ""
    var status = "active"
    var isAvailable = true
    var isMarked = false
    /// O1: оптовые ступени нового товара. Поле необязательное — старые черновики читаются.
    var tiers: [DraftTier]?
    /// А2786: «Название в чеке». Необязательное — старые черновики читаются.
    var receiptName: String?
    /// Последняя попытка создания ушла на сервер, а ответа не было (обрыв,
    /// выгрузка приложения посреди запроса): товар мог уже создаться.
    var maybeSent = false
    var savedAt = Date()

    /// Есть что восстанавливать: хоть одно поле заполнено.
    var hasContent: Bool {
        let texts = [name, descriptionText, price, priceOld, weight, article, barcode, receiptName ?? "",
                     calories, proteins, fats, carbs]
        return texts.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            || !tags.isEmpty || !allergens.isEmpty || categoryId != nil
            || !(tiers ?? []).isEmpty
    }
}

/// 25-SI-1: толерантное чтение. Синтезированный init(from:) требует КАЖДЫЙ ключ, даже у полей
/// со значением по умолчанию: черновик, сохранённый прошлой версией (без нового поля или с другим
/// типом значения), не читался бы и набранный товар пропадал. Теперь недостающее или не того типа
/// поле берёт значение по умолчанию, остальное сохраняется. Формат записи не меняется.
extension ProductDraft {
    enum CodingKeys: String, CodingKey {
        case name, descriptionText, categoryId, type, price, priceOld, unit, weight, article, barcode
        case tags, allergens, calories, proteins, fats, carbs, status, isAvailable, isMarked
        case tiers, receiptName, maybeSent, savedAt
    }

    init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func str(_ k: CodingKeys, _ def: String) -> String { (try? c.decode(String.self, forKey: k)) ?? def }
        func flag(_ k: CodingKeys, _ def: Bool) -> Bool { (try? c.decode(Bool.self, forKey: k)) ?? def }
        name = str(.name, ""); descriptionText = str(.descriptionText, "")
        categoryId = try? c.decode(Int.self, forKey: .categoryId)
        type = str(.type, "product"); price = str(.price, ""); priceOld = str(.priceOld, "")
        unit = str(.unit, ""); weight = str(.weight, ""); article = str(.article, ""); barcode = str(.barcode, "")
        tags = (try? c.decode([String].self, forKey: .tags)) ?? []
        allergens = (try? c.decode([String].self, forKey: .allergens)) ?? []
        calories = str(.calories, ""); proteins = str(.proteins, ""); fats = str(.fats, ""); carbs = str(.carbs, "")
        status = str(.status, "active")
        isAvailable = flag(.isAvailable, true); isMarked = flag(.isMarked, false)
        tiers = try? c.decode([DraftTier].self, forKey: .tiers)
        receiptName = try? c.decode(String.self, forKey: .receiptName)
        maybeSent = flag(.maybeSent, false)
        savedAt = (try? c.decode(Date.self, forKey: .savedAt)) ?? Date()
    }
}

/// Строка оптовой ступени в черновике (текст как ввёл продавец).
struct DraftTier: Codable, Equatable {
    var qty = ""
    var price = ""
}

extension DraftTier {
    enum CodingKeys: String, CodingKey { case qty, price }
    init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        qty = (try? c.decode(String.self, forKey: .qty)) ?? ""
        price = (try? c.decode(String.self, forKey: .price)) ?? ""
    }
}

@MainActor
enum ProductDraftStore {
    /// Черновик старше недели не восстанавливаем: это уже не «вернулся к форме».
    private static let maxAge: TimeInterval = 7 * 24 * 3600
    private static let prefix = "seller_product_draft_v1_"

    /// Ключ черновика для текущих аккаунта и организации. Карточка берёт его
    /// ОДИН раз при открытии и дальше пользуется только им: переключение
    /// магазина (в т.ч. по push) иначе писало черновик точки А под ключом Б,
    /// а clear() стирал черновик Б.
    static func currentKey() -> String? {
        guard let shop = Session.shared.activeShopId else { return nil }
        let user = Session.shared.user?.id ?? 0
        return prefix + "\(user)_\(shop)"
    }

    static func load(key: String?) -> ProductDraft? {
        guard let k = key, let data = UserDefaults.standard.data(forKey: k),
              let d = try? JSONDecoder().decode(ProductDraft.self, from: data) else {
            // Обрезанная/нечитаемая запись: стираем, чтобы не лежала вечно.
            if let k = key, UserDefaults.standard.data(forKey: k) != nil { UserDefaults.standard.removeObject(forKey: k) }
            return nil
        }
        guard Date().timeIntervalSince(d.savedAt) < maxAge, d.hasContent else {
            UserDefaults.standard.removeObject(forKey: k)
            return nil
        }
        return d
    }

    static func save(_ draft: ProductDraft, key: String?) {
        guard let k = key else { return }
        guard draft.hasContent else { UserDefaults.standard.removeObject(forKey: k); return }
        var d = draft
        d.savedAt = Date()
        if let data = try? JSONEncoder().encode(d) { UserDefaults.standard.set(data, forKey: k) }
    }

    static func clear(key: String?) {
        guard let k = key else { return }
        UserDefaults.standard.removeObject(forKey: k)
    }

    /// «Выйти из аккаунта» вручную: черновики всех точек этого телефона стираем —
    /// набранное не должно достаться следующему, кто войдёт.
    static func clearAll() {
        let d = UserDefaults.standard
        for k in d.dictionaryRepresentation().keys where k.hasPrefix(prefix) { d.removeObject(forKey: k) }
    }
}
