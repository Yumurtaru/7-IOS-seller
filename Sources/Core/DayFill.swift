import Foundation

/// Круг Ж: дозаполнение дней без заказов нулями (как `fillDays` в кабинете).
/// Сервер отдаёт в графиках только дни с продажами и рядом границы периода
/// `from`/`to` («ГГГГ-ММ-ДД», местные даты заведения). Даты разбираются руками
/// (без часовых поясов), поэтому сдвига дня нет ни в каком поясе телефона.
enum DayFill {
    /// Предел длины ряда: защита от кривых границ (год — 366 дней).
    static let maxDays = 400

    private static let monthAbbr = ["янв.", "февр.", "мар.", "апр.", "мая", "июн.",
                                    "июл.", "авг.", "сент.", "окт.", "нояб.", "дек."]

    /// «2026-11-05» → (2026, 11, 5); иначе nil.
    static func parts(_ s: String?) -> (y: Int, m: Int, d: Int)? {
        guard let s = s, s.count >= 10 else { return nil }
        let head = String(s.prefix(10))
        let a = head.split(separator: "-", omittingEmptySubsequences: false)
        guard a.count == 3, let y = Int(a[0]), let m = Int(a[1]), let d = Int(a[2]),
              y >= 1970, y <= 2100, m >= 1, m <= 12, d >= 1, d <= 31 else { return nil }
        return (y, m, d)
    }

    private static func daysIn(_ y: Int, _ m: Int) -> Int {
        switch m {
        case 2: return (y % 4 == 0 && (y % 100 != 0 || y % 400 == 0)) ? 29 : 28
        case 4, 6, 9, 11: return 30
        default: return 31
        }
    }

    private static func key(_ y: Int, _ m: Int, _ d: Int) -> String {
        let mm = m < 10 ? "0\(m)" : "\(m)"
        let dd = d < 10 ? "0\(d)" : "\(d)"
        return "\(y)-\(mm)-\(dd)"
    }

    /// Все даты от `from` до `to` включительно; пусто, если границы не разобрались
    /// или `from` позже `to`; ряд длиннее `maxDays` — пусто (рисуем как пришло).
    static func range(from: String?, to: String?) -> [String] {
        guard let a = parts(from), let b = parts(to) else { return [] }
        var out: [String] = []
        var y = a.y, m = a.m, d = a.d
        let last = key(b.y, b.m, b.d)
        while out.count <= maxDays {
            let k = key(y, m, d)
            if k > last { return out }
            out.append(k)
            d += 1
            if d > daysIn(y, m) { d = 1; m += 1; if m > 12 { m = 1; y += 1 } }
        }
        return []
    }

    /// Ряд по всем дням периода: недостающие дни — `zero(день)`. Если границ нет
    /// или ряд слишком длинный — исходный порядок без изменений. Дни вне границ
    /// (если сервер прислал) остаются в ряду.
    static func fill<T>(_ points: [T], from: String?, to: String?,
                        key: (T) -> String?, zero: (String) -> T) -> [T] {
        let days = range(from: from, to: to)
        if days.isEmpty { return points }
        var byKey: [String: T] = [:]
        var extra: [(String, T)] = []
        for p in points {
            guard let k = key(p), !k.isEmpty else { continue }
            let kk = String(k.prefix(10))
            if byKey[kk] == nil { byKey[kk] = p }
        }
        let inRange = Set(days)
        for (k, v) in byKey where !inRange.contains(k) { extra.append((k, v)) }
        var all: [(String, T)] = days.map { ($0, byKey[$0] ?? zero($0)) }
        all.append(contentsOf: extra)
        all.sort { $0.0 < $1.0 }
        return all.map { $0.1 }
    }

    /// «5 нояб.» из «2026-11-05»; непонятное значение возвращается как есть.
    static func shortLabel(_ s: String?) -> String {
        guard let p = parts(s) else { return s ?? "" }
        return "\(p.d) \(monthAbbr[p.m - 1])"
    }

    /// До `count` равномерно выбранных ключей для подписей оси (первый и последний — всегда).
    static func axisKeys(_ keys: [String], count: Int = 4) -> [String] {
        let n = keys.count
        if n <= count { return keys }
        var out: [String] = []
        let steps = max(count - 1, 1)
        for i in 0..<count {
            let idx = Int((Double(i) * Double(n - 1) / Double(steps)).rounded())
            let k = keys[min(max(idx, 0), n - 1)]
            if !out.contains(k) { out.append(k) }
        }
        return out
    }
}
