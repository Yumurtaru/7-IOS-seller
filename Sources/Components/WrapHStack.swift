import SwiftUI

/// Горизонтальный ряд, который переносит элементы на новую строку, когда они не помещаются
/// (iPhone SE, 320 pt: ряд из 3–5 кнопок обрезался за краем). На обычном телефоне,
/// где всё помещается, выглядит как обычный HStack.
struct WrapHStack: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 6

    private struct Result {
        var frames: [CGRect] = []
        var size: CGSize = .zero
    }

    private func arrange(maxWidth: CGFloat, subviews: Subviews) -> Result {
        var res = Result()
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowH: CGFloat = 0
        var usedW: CGFloat = 0
        for sub in subviews {
            let s = sub.sizeThatFits(.unspecified)
            if x > 0 && x + s.width > maxWidth {
                x = 0
                y += rowH + lineSpacing
                rowH = 0
            }
            res.frames.append(CGRect(x: x, y: y, width: s.width, height: s.height))
            x += s.width + spacing
            rowH = max(rowH, s.height)
            usedW = max(usedW, x - spacing)
        }
        res.size = CGSize(width: usedW, height: subviews.isEmpty ? 0 : y + rowH)
        return res
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let w = proposal.width ?? .infinity
        return arrange(maxWidth: w, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let res = arrange(maxWidth: bounds.width, subviews: subviews)
        for (i, sub) in subviews.enumerated() where i < res.frames.count {
            let f = res.frames[i]
            sub.place(at: CGPoint(x: bounds.minX + f.minX, y: bounds.minY + f.minY),
                      anchor: .topLeading,
                      proposal: ProposedViewSize(width: f.width, height: f.height))
        }
    }
}
