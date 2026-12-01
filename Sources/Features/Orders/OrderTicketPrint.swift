import Foundation
import UIKit

// ============================================================================
//  Печать заказа / кухонного тикета: AirPrint через UIPrintInteractionController
//  и простой HTML (UIMarkupTextPrintFormatter). Сервер не нужен — печатаем то,
//  что уже есть в карточке заказа.
// ============================================================================

enum OrderTicketPrint {
    /// Показать системное окно печати. Возвращает текст ошибки (нет печати) или nil.
    @MainActor
    static func present(_ o: OrderDetail, orderId: Int) -> String? {
        guard UIPrintInteractionController.isPrintingAvailable else {
            return "Печать на этом устройстве недоступна"
        }
        let number = o.dailyNumber ?? o.id ?? orderId
        let info = UIPrintInfo(dictionary: nil)
        info.outputType = .general
        info.jobName = "Заказ №\(number)"
        let formatter = UIMarkupTextPrintFormatter(markupText: html(o, orderId: orderId, shopName: Session.shared.shopName))
        formatter.perPageContentInsets = UIEdgeInsets(top: 28, left: 28, bottom: 28, right: 28)
        let pc = UIPrintInteractionController.shared
        pc.printInfo = info
        pc.printFormatter = formatter
        _ = pc.present(animated: true, completionHandler: nil)
        return nil
    }

    /// «Сдача с»: покупатель пишет как придётся («5000,5», «5000 р», «5 000 ₽») —
    /// число показываем суммой («5 000 ₽»), иной текст — как есть (паритет с Android).
    static func changeFromText(_ raw: String) -> String {
        var t = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for suffix in ["рублей", "руб.", "руб", "р.", "р", "₽"] where t.hasSuffix(suffix) {
            t = String(t.dropLast(suffix.count))
            break
        }
        if let v = Money.strict(t.trimmingCharacters(in: .whitespaces)), v > 0 {
            return Money.rub(v)
        }
        return raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func html(_ o: OrderDetail, orderId: Int, shopName: String) -> String {
        let number = o.dailyNumber ?? o.id ?? orderId
        var out: [String] = []
        out.append("<html><head><meta charset=\"utf-8\"><style>")
        out.append("body{font-family:-apple-system,Helvetica,Arial;font-size:12pt;color:#000}")
        out.append("h1{font-size:20pt;margin:0 0 4pt 0}")
        out.append(".muted{color:#555;font-size:10pt}")
        out.append(".big{font-size:15pt;font-weight:bold;margin:6pt 0}")
        out.append("table{width:100%;border-collapse:collapse;margin-top:6pt}")
        out.append("td{padding:3pt 4pt;vertical-align:top}")
        out.append("td.l{color:#555;width:32%}")
        out.append("tr.it td{border-bottom:1px solid #ccc}")
        out.append("td.r{text-align:right;white-space:nowrap}")
        out.append(".mod{color:#444;font-size:10pt}")
        out.append("</style></head><body>")
        if !shopName.isEmpty { out.append("<div class=\"muted\">\(esc(shopName))</div>") }
        out.append("<h1>Заказ №\(number)</h1>")
        out.append("<div class=\"muted\">\(esc(DateFmt.short(o.createdAt))) · \(esc(o.statusText(o.status)))</div>")
        if let pre = o.preorderAt, !pre.isEmpty {
            out.append("<div class=\"big\">Ко времени: \(esc(DateFmt.wall(pre)))</div>")
        }

        // Получение, адрес, клиент, оплата.
        var rows: [String] = []
        func row(_ label: String, _ value: String?) {
            guard let v = value?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty else { return }
            rows.append("<tr><td class=\"l\">\(esc(label))</td><td>\(esc(v))</td></tr>")
        }
        row("Получение", PaymentLabels.delivery(o.deliveryType))
        row("Стол", o.tableNumber)
        row("Адрес", o.addressLine)
        row("Детали", o.addressExtras)
        if o.leaveAtDoor == true { row("Передача", "Оставить у двери") }
        row("Получатель", joinedNonEmpty([o.recipientName, o.recipientPhone], separator: " · "))
        row("Клиент", joinedNonEmpty([o.client, o.clientPhone], separator: " · "))
        var pay = PaymentLabels.type(o.paymentType, delivery: o.deliveryType)
        if o.paymentStatus == "paid" { pay += " · Оплачен" }
        row("Оплата", pay)
        if (o.paymentType ?? "").isEmpty || o.paymentType == "cash", let note = o.paymentNote, !note.isEmpty {
            row("Сдача с", changeFromText(note))
        }
        if !rows.isEmpty { out.append("<table>" + rows.joined() + "</table>") }

        // Состав.
        var items: [String] = []
        for item in o.items ?? [] {
            let unit = (item.unit ?? "").isEmpty || item.unit == "шт" ? "" : " " + (item.unit ?? "")
            var name = esc(item.name ?? "Позиция")
            for m in item.modifiers {
                name += "<div class=\"mod\">+ \(esc(m.name))</div>"
            }
            if item.courseWait == true, let c = item.course {
                name += "<div class=\"mod\">Курс \(c)</div>"
            }
            if let s = item.substitute, s.status == "accepted" || s.status == "auto", s.outcome != "removed" {
                name += "<div class=\"mod\">Замена: \(esc(s.name ?? "товар"))</div>"
            }
            let qty = "×" + QtyFmt.qty(item.qty ?? 1) + unit
            items.append("<tr class=\"it\"><td>\(name)</td><td class=\"r\">\(esc(qty))</td><td class=\"r\">\(esc(Money.rub(item.price)))</td></tr>")
        }
        if !items.isEmpty {
            out.append("<div class=\"big\">Состав</div><table>" + items.joined() + "</table>")
        }

        // Комментарии.
        let comment = noteWithoutClientTail(o)
        if !comment.isEmpty { out.append("<p><b>Комментарий:</b> \(esc(comment))</p>") }
        if let cc = o.clientComment?.trimmingCharacters(in: .whitespacesAndNewlines), !cc.isEmpty {
            out.append("<p><b>Комментарий клиента:</b> \(esc(cc))</p>")
        }

        // Суммы.
        var sums: [String] = []
        func sum(_ label: String, _ value: String) {
            sums.append("<tr><td class=\"l\">\(esc(label))</td><td class=\"r\">\(esc(value))</td></tr>")
        }
        sum("Товары", Money.rub(o.subtotal))
        if let d = o.deliveryPrice, d > 0 { sum("Доставка", Money.rub(d)) }
        if let f = o.serviceFee, f > 0 { sum("Сервисный сбор", Money.rub(f)) }
        if let disc = o.discount, disc > 0 { sum("Скидка", "−" + Money.rub(disc)) }
        if let t = o.tip, t > 0 { sum("Чаевые курьеру", "+" + Money.rub(t)) }
        if let pts = o.pointsSpent, pts > 0 { sum("Оплачено баллами", "−" + Money.rub(pts)) }
        sums.append("<tr><td class=\"l\"><b>Итого</b></td><td class=\"r\"><b>\(esc(Money.rub(o.total)))</b></td></tr>")
        out.append("<table>" + sums.joined() + "</table>")
        out.append("</body></html>")
        return out.joined(separator: "\n")
    }

    /// Текст клиента сервер дописывает хвостом в comment (« · Комментарий: …») — без повтора.
    private static func noteWithoutClientTail(_ o: OrderDetail) -> String {
        let c = (o.comment ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard let cc = o.clientComment, !cc.isEmpty else { return c }
        let tail = " · Комментарий: " + cc
        guard c.hasSuffix(tail) else { return c }
        return String(c.dropLast(tail.count))
    }

    private static func esc(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}
