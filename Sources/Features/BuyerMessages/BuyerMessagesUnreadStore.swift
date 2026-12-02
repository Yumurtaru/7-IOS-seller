import Combine
import Foundation
import UIKit

// ============================================================================
//  Значок раздела «Сообщения покупателей» (Круг Н, П-103): GET /api/seller/live →
//  shop_chat (int — непрочитанные; null — у сотрудника нет права «Заказы» или раздела
//  нет на сервере: пункт скрыт). Не чаще раза в 60 с: запуск, смена точки, возврат
//  в приложение, открытие «Ещё». Фонового опроса нет.
//  Класс без @MainActor (как ShopSupportUnreadStore): его берут через
//  @ObservedObject … = .shared; состояние меняется только в методах @MainActor.
// ============================================================================

final class BuyerMessagesUnreadStore: ObservableObject {
    static let shared = BuyerMessagesUnreadStore()

    /// nil — раздел скрыт (нет права, старый сервер, ещё не ответил).
    @Published private(set) var count: Int?

    private var shopId: Int?
    private var nextAllowed = Date.distantPast
    private var inFlight = false
    private var bag = Set<AnyCancellable>()
    private var activated = false

    private init() {}

    /// Число для бейджа вкладки «Ещё» (раздела нет — 0).
    var badge: Int { count ?? 0 }

    @MainActor
    private func activateIfNeeded() {
        guard !activated else { return }
        activated = true
        Session.shared.$activeShopId
            .removeDuplicates()
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { _ in
                Task { @MainActor in BuyerMessagesUnreadStore.shared.refreshIfStale() }
            }
            .store(in: &bag)
        NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)
            .receive(on: DispatchQueue.main)
            .sink { _ in
                Task { @MainActor in BuyerMessagesUnreadStore.shared.refreshIfStale() }
            }
            .store(in: &bag)
    }

    /// Выход из аккаунта: чужое число и привязку к точке не оставляем.
    @MainActor
    func resetAfterLogout() {
        count = nil
        shopId = nil
        nextAllowed = .distantPast
    }

    @MainActor
    func refreshIfStale() {
        activateIfNeeded()
        let s = Session.shared
        guard s.isLoggedIn, let shop = s.activeShopId else {
            count = nil
            return
        }
        if shop != shopId {
            shopId = shop
            count = nil
            nextAllowed = .distantPast
        }
        guard !inFlight, Date() >= nextAllowed else { return }
        inFlight = true
        nextAllowed = Date().addingTimeInterval(60)
        Task { @MainActor in
            await self.load(shop: shop)
        }
    }

    private static func sectionUnavailable(_ error: Error) -> Bool {
        let codes: [Int] = [403, 404, 405]
        if let d = error as? APIDetailedError { return codes.contains(d.status) }
        if let e = error as? APIError {
            switch e {
            case .http(let c): return codes.contains(c)
            case .decoding: return true
            default: return false
            }
        }
        return false
    }

    @MainActor
    private func load(shop: Int) async {
        do {
            let n = try await API.shared.sellerLiveShopChat()
            // Пока шёл запрос, сменили точку или вышли — чужой счётчик не пишем.
            if Session.shared.isLoggedIn, Session.shared.activeShopId == shop, shopId == shop {
                count = n.map { Swift.max(0, $0) }
            }
        } catch {
            // Раздел прячем только когда сервер его не знает/не пускает (404/405/403, не-JSON);
            // сетевая ошибка, таймаут, 5xx — прежнее значение, повтор через минуту.
            if shopId == shop {
                if Self.sectionUnavailable(error) {
                    count = nil
                    nextAllowed = Date().addingTimeInterval(300)
                }
            }
        }
        inFlight = false
        // Точку сменили, пока шёл запрос: ответ прежней не записан — спрашиваем за новую.
        if shopId != shop || Session.shared.activeShopId != shop { refreshIfStale() }
    }

    /// Push shop_message при открытом приложении — счётчик сразу, без минутной паузы.
    @MainActor
    func forceRefresh() {
        nextAllowed = .distantPast
        refreshIfStale()
    }

    /// Свежее число из открытого списка/переписки (unread_total). Раздел уже виден.
    @MainActor
    func update(unread n: Int) {
        activateIfNeeded()
        guard Session.shared.activeShopId != nil else { return }
        shopId = Session.shared.activeShopId
        count = Swift.max(0, n)
        nextAllowed = Date().addingTimeInterval(60)
    }
}

extension Notification.Name {
    /// Push shop_message при открытом приложении: открытый список «Сообщения покупателей» перечитывается.
    static let buyerMessagesPush = Notification.Name("ru.marketplace.business.buyerMessagesPush")
}
