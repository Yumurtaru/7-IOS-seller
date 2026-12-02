import Foundation
import SwiftUI   // AttributeScopes.SwiftUIAttributes (подчёркивание ссылки)

// Волна 53/59 (SI-1): паритет с Android core/ChatLinks.kt. Ссылки (http/https) и телефоны в тексте
// сообщения чата. Только эти схемы; концевая пунктуация в ссылку не входит. Диапазоны — в UTF-16
// (NSRange), как их отдаёт NSRegularExpression.

struct ChatLink: Equatable {
    let range: NSRange
    let target: String   // https://… или tel:+7…
}

enum ChatLinks {
    private static let urlRegex = try? NSRegularExpression(pattern: #"https?://[^\s<>"]+"#, options: [.caseInsensitive])
    // Пробел, NBSP, дефис, скобки — но не перевод строки.
    private static let phoneRegex = try? NSRegularExpression(pattern: #"(?<![\w/])\+?\d[\d \u00A0\-()]{8,18}\d"#)
    private static let dateRegex = try? NSRegularExpression(pattern: #"^\d{4}-\d{2}-\d{2}"#)

    static func find(in text: String?) -> [ChatLink] {
        guard let text, !text.isEmpty, let urlRegex, let phoneRegex else { return [] }
        let ns = text as NSString
        let full = NSRange(location: 0, length: ns.length)
        var out: [ChatLink] = []
        let trailing = Set(".,;:!?)»".utf16)
        for m in urlRegex.matches(in: text, options: [], range: full) {
            var end = m.range.location + m.range.length
            while end > m.range.location, trailing.contains(ns.character(at: end - 1)) { end -= 1 }
            if end - m.range.location > 8 {
                let r = NSRange(location: m.range.location, length: end - m.range.location)
                out.append(ChatLink(range: r, target: ns.substring(with: r)))
            }
        }
        for m in phoneRegex.matches(in: text, options: [], range: full) {
            let r = m.range
            let s = r.location, e = r.location + r.length
            if out.contains(where: { s < $0.range.location + $0.range.length && e > $0.range.location }) { continue }
            let value = ns.substring(with: r)
            let digits = value.filter { $0.isASCII && $0.isNumber }
            if !(10...15).contains(digits.count) { continue }
            let vr = NSRange(location: 0, length: (value as NSString).length)
            if let dateRegex, dateRegex.firstMatch(in: value, options: [], range: vr) != nil { continue }
            let plus = value.hasPrefix("+")
            let first = digits.first
            if !plus {
                let ru = (digits.count == 11 && (first == "7" || first == "8"))
                    || (digits.count == 10 && first != nil && "3489".contains(first!))
                if !ru { continue }
            }
            let num: String
            if plus { num = "+" + digits }
            else if digits.count == 11 && (first == "8" || first == "7") { num = "+7" + String(digits.dropFirst()) }
            else if digits.count == 10 { num = "+7" + digits }
            else { num = "+" + digits }
            out.append(ChatLink(range: r, target: "tel:" + num))
        }
        return out.sorted { $0.range.location < $1.range.location }
    }

    /// Текст с нажимаемыми кусками. Не LocalizedStringKey: markdown из чужого текста не разбираем.
    static func attributed(_ text: String) -> AttributedString {
        var attr = AttributedString(text)
        for link in find(in: text) {
            guard let url = URL(string: link.target),
                  let sr = Range(link.range, in: text),
                  let lo = AttributedString.Index(sr.lowerBound, within: attr),
                  let hi = AttributedString.Index(sr.upperBound, within: attr) else { continue }
            attr[lo..<hi].link = url
            attr[lo..<hi][AttributeScopes.SwiftUIAttributes.UnderlineStyleAttribute.self] = .single
        }
        return attr
    }
}
