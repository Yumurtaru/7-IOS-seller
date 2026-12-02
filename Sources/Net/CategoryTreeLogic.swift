import Foundation

// ============================================================================
//  Категории товаров — до трёх уровней (категория → подкатегория → 3-й уровень).
//  Чистая логика по id/parent_id: глубина по цепочке родителей (старый сервер
//  поля depth не шлёт), высота поддерева, потомки, допустимые родители.
//  Корень с платформенным parent_id, которого нет среди категорий магазина, —
//  корень. Петли в parent_id не зацикливают расчёт.
// ============================================================================

protocol CategoryTreeNode {
    var nodeId: Int { get }
    /// Настоящий родитель (0 — корень).
    var nodeParent: Int { get }
    /// Глубина с сервера (1…3), nil — старый сервер.
    var nodeDepth: Int? { get }
}

extension ProductCategory: CategoryTreeNode {
    var nodeId: Int { categoryId }
    var nodeParent: Int { max(0, parentId ?? 0) }
    var nodeDepth: Int? { depth }
}

extension SellerCategory: CategoryTreeNode {
    var nodeId: Int { categoryId }
    var nodeParent: Int { max(0, treeParentId ?? parentId ?? 0) }
    var nodeDepth: Int? { depth }
}

/// Вариант родителя в форме категории.
struct CategoryParentOption: Identifiable {
    let cat: ProductCategory
    /// Глубина самого родителя: 1 или 2.
    let depth: Int
    var id: Int { cat.categoryId }
}

enum CategoryTreeLogic {
    static let maxDepth = 3

    /// Глубина каждой категории: 1 — верхний уровень. Сервер прислал depth — берём его,
    /// иначе считаем по цепочке parent_id.
    static func depths<C: CategoryTreeNode>(_ items: [C]) -> [Int: Int] {
        var parent: [Int: Int] = [:]
        for c in items { parent[c.nodeId] = c.nodeParent }
        var out: [Int: Int] = [:]
        for c in items {
            if let d = c.nodeDepth, d >= 1, d <= maxDepth { out[c.nodeId] = d; continue }
            var d = 1
            var cur = c.nodeParent
            var seen: Set<Int> = [c.nodeId]
            while cur > 0, let next = parent[cur], !seen.contains(cur), d < 10 {
                seen.insert(cur)
                d += 1
                cur = next
            }
            out[c.nodeId] = d
        }
        return out
    }

    static func children<C: CategoryTreeNode>(_ items: [C]) -> [Int: [Int]] {
        var ids = Set<Int>()
        for c in items { ids.insert(c.nodeId) }
        var kids: [Int: [Int]] = [:]
        for c in items where c.nodeParent > 0 && c.nodeParent != c.nodeId && ids.contains(c.nodeParent) {
            kids[c.nodeParent, default: []].append(c.nodeId)
        }
        return kids
    }

    /// Потомки категории (без неё самой).
    static func descendants<C: CategoryTreeNode>(of id: Int, in items: [C]) -> Set<Int> {
        let kids = children(items)
        var out = Set<Int>()
        var stack = kids[id] ?? []
        while let n = stack.popLast() {
            if n == id || out.contains(n) { continue }
            out.insert(n)
            stack.append(contentsOf: kids[n] ?? [])
        }
        return out
    }

    /// Высота поддерева: 1 — без подкатегорий, 2 — есть дети, 3 — есть внуки.
    static func height<C: CategoryTreeNode>(of id: Int, in items: [C]) -> Int {
        let kids = children(items)
        var best = 1
        var seen: Set<Int> = [id]
        var level = [id]
        var h = 1
        while !level.isEmpty && h < 10 {
            var next: [Int] = []
            for n in level {
                for k in kids[n] ?? [] where !seen.contains(k) {
                    seen.insert(k)
                    next.append(k)
                }
            }
            if next.isEmpty { break }
            h += 1
            best = h
            level = next
        }
        return best
    }

    /// Родители для выбора: только L1 и L2; без самой категории и её потомков;
    /// без пунктов, где глубина родителя + высота переносимого поддерева > 3.
    /// `editingId` = 0 — новая категория (высота 1).
    static func parentOptions(_ items: [ProductCategory], editingId: Int) -> [CategoryParentOption] {
        let depth = depths(items)
        let banned: Set<Int> = editingId > 0 ? descendants(of: editingId, in: items).union([editingId]) : []
        let h = editingId > 0 ? height(of: editingId, in: items) : 1
        var out: [CategoryParentOption] = []
        for c in items {
            let d = depth[c.categoryId] ?? 1
            if banned.contains(c.categoryId) || d > 2 || d + h > maxDepth { continue }
            out.append(CategoryParentOption(cat: c, depth: d))
        }
        return out
    }
}
