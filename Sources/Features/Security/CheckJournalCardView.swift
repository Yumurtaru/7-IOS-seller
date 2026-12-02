import SwiftUI
import UIKit

// ============================================================================
//  Круг В (п. 11): карточка чека журнала — «Было» и «Стало» (изменённое
//  подсвечено), строка «причина · кассир · время · исход», шаги чека и заказ.
//  Чек журнала (32 hex) дочитывается с сервера (GET /check-journal/{key});
//  у чека старой кассы (source = audit) шаги уже пришли в списке.
// ============================================================================

struct CheckJournalCardView: View {
    let check: CJCheck
    var suspicious = 30
    @State private var card: CJCard?
    @State private var state: LoadState = .idle
    @State private var copied = false

    private var shown: CJCheck { card?.check ?? check }
    private var steps: [CJStep] { card.map { $0.steps } ?? check.steps }
    private var canLoad: Bool { check.source != "audit" && CJLogic.isJournalKey(check.checkKey) }
    private var screenTitle: String {
        if let n = CJLogic.receiptNumber(shown) { return "Чек № \(n)" }
        return "Чек"
    }
    private var copyTitle: String { copied ? "Скопировано" : "Скопировать время" }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                header
                compareBlock
                if let note = shown.note, !note.isEmpty {
                    Text(note).font(.footnote).foregroundColor(Brand.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if case .failed(let text) = state {
                    Text("Шаги чека не загрузились: \(text)")
                        .font(.footnote)
                        .foregroundColor(Brand.red)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Повторить") { Task { await load() } }
                        .font(.footnote.weight(.semibold))
                        .foregroundColor(Brand.accent)
                } else if state == .loading {
                    HStack { Spacer(); ProgressView(); Spacer() }
                }
                if !steps.isEmpty { stepsCard }
                if let o = card?.order { orderCard(o) }
                copyButton
            }
            .padding(16)
        }
        .background(Brand.bg.ignoresSafeArea())
        .navigationTitle(screenTitle)
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { if canLoad { await load() } }
        .task { if canLoad && card == nil && state != .loading { await load() } }
    }

    private func load() async {
        guard let key = check.checkKey else { return }
        state = .loading
        let r = await CJFetch.run(permission: "Безопасность и журнал") { try await API.shared.checkJournalCard(key: key) }
        switch r {
        case .ok(let c):
            card = c
            state = .loaded
        case .failed(let text):
            state = .failed(text)
        case .cancelled:
            state = .idle
        }
    }

    // ── Шапка ───────────────────────────────────────────────────────────────
    private var header: some View {
        let c = shown
        let level = CJLogic.riskLevel(c.risk?.score, suspicious: suspicious)
        return SectionCard {
            HStack(alignment: .firstTextBaseline) {
                Text(CJView.period(c))
                    .font(.headline)
                    .foregroundColor(Brand.text)
                Spacer()
                CJView.riskBadge(c.risk?.score, level: level)
            }
            Text(CJView.whereLine(c)).font(.subheadline).foregroundColor(Brand.muted)
            HStack(spacing: 6) {
                StatusBadge(text: c.statusLabel ?? (c.status ?? ""), color: CJView.statusColor(c.status))
                if let n = c.mergedFragments, n > 0 {
                    StatusBadge(text: "удалений до оплаты склеено: \(n)", color: Brand.muted)
                }
            }
            CJView.flags(c)
        }
    }

    // ── Было / Стало ────────────────────────────────────────────────────────
    @ViewBuilder
    private var compareBlock: some View {
        let c = shown
        let out = CJLogic.outcome(c.outcome, status: c.status)
        if let cmp = c.compare {
            if CJLogic.hasChanges(c) {
                CJReceiptCard(title: "Было", subtitle: CJLogic.dayMonthTime(c.openedAt),
                              rows: cmp.lines.filter { $0.q0 != nil }.map { CJReceiptRow(before: $0) },
                              total: cmp.beforeTotal, small: nil)
                CJReceiptCard(title: "Стало", subtitle: afterSubtitle(c),
                              rows: cmp.lines.compactMap { CJReceiptRow(after: $0) },
                              total: cmp.afterTotal, small: deltaText(cmp))
                if let n = cmp.note, !n.isEmpty {
                    Text(n).font(.caption).foregroundColor(Brand.muted)
                }
                let line = CJLogic.summaryLine(c)
                if !line.isEmpty {
                    Text(line).font(.subheadline).foregroundColor(Brand.text)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                CJReceiptCard(title: "Чек", subtitle: afterSubtitle(c),
                              rows: cmp.lines.compactMap { CJReceiptRow(after: $0) },
                              total: cmp.afterTotal, small: nil)
                Text("Изменений в чеке не было").font(.subheadline).foregroundColor(Brand.muted)
            }
        } else {
            CJView.deltaLine(c)
        }
        Text(out.text)
            .font(.subheadline.weight(out.bad ? .semibold : .regular))
            .foregroundColor(out.bad ? Brand.red : Brand.text)
    }

    private func afterSubtitle(_ c: CJCheck) -> String {
        var s = CJLogic.dayMonthTime(c.lastAt ?? c.openedAt)
        if let n = CJLogic.receiptNumber(c) { s += " · Чек № \(n)" }
        return s
    }

    /// «было 1 200 ₽, −300 ₽»; итог не изменился — пусто.
    private func deltaText(_ cmp: CJCompare) -> String? {
        let d = cmp.delta ?? 0
        let mag = d < 0 ? -d : d
        guard mag >= Decimal(5) / Decimal(1000) else { return nil }
        let sign = d < 0 ? "\u{2212}" : "+"
        if let b = cmp.beforeTotal { return "было \(Money.rub(b)), \(sign)\(Money.rub(mag))" }
        return "\(sign)\(Money.rub(mag))"
    }

    // ── Шаги ────────────────────────────────────────────────────────────────
    private var stepsCard: some View {
        SectionCard(title: "Шаги") {
            ForEach(Array(steps.enumerated()), id: \.offset) { pair in
                stepRow(pair.element)
                if pair.offset < steps.count - 1 { Divider() }
            }
        }
    }

    private func stepRow(_ s: CJStep) -> some View {
        let isCut = !(s.cut ?? "").isEmpty
        return HStack(alignment: .top, spacing: 8) {
            Rectangle()
                .fill(isCut ? Brand.red : (s.discrepancy == true ? SR.warning : Brand.border))
                .frame(width: 3)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(CJLogic.hm(s.at)) · \(s.label ?? (s.action ?? ""))")
                    .font(.subheadline.weight(isCut ? .semibold : .regular))
                    .foregroundColor(isCut ? Brand.red : Brand.text)
                if let n = s.lineName, !n.isEmpty {
                    Text(n).font(.caption).foregroundColor(Brand.text)
                }
                if let q = CJLogic.stepQty(s) {
                    Text(q).font(.caption).foregroundColor(Brand.muted)
                }
                if let cut = s.cutSum, isCut {
                    Text("на \(Money.rub(cut))").font(.caption.weight(.semibold)).foregroundColor(Brand.red)
                } else if let a = s.amount, a != 0 {
                    Text(Money.rub(a)).font(.caption).foregroundColor(Brand.muted)
                }
                if let tb = s.totalBefore, let ta = s.totalAfter, tb != ta {
                    Text("итог: \(Money.rub(tb)) → \(Money.rub(ta))").font(.caption).foregroundColor(Brand.muted)
                }
                if let r = s.reason, !r.isEmpty {
                    Text("причина: \(r)").font(.caption).foregroundColor(Brand.text)
                } else if isCut {
                    Text("причина не указана").font(.caption).foregroundColor(Brand.muted)
                }
                if let a = s.approvedBy, !a.isEmpty {
                    Text("подтвердил: \(a)").font(.caption).foregroundColor(Brand.muted)
                }
                if let who = s.cashier, !who.isEmpty {
                    Text(who).font(.caption2).foregroundColor(Brand.muted)
                }
                if s.discrepancy == true {
                    Text("расхождение с чеком кассы").font(.caption2).foregroundColor(SR.warningBadge)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    // ── Заказ ───────────────────────────────────────────────────────────────
    private func orderCard(_ o: CJOrder) -> some View {
        SectionCard(title: "Заказ № \(o.number ?? (o.orderId ?? 0))") {
            ForEach(Array(o.items.enumerated()), id: \.offset) { pair in
                let it = pair.element
                HStack(alignment: .firstTextBaseline) {
                    Text(it.name ?? "").font(.subheadline).foregroundColor(Brand.text)
                    Spacer()
                    Text("\(CJLogic.qty(it.qty)) × \(CJLogic.money(it.price))")
                        .font(.caption).foregroundColor(Brand.muted)
                }
            }
            HStack {
                Text("Итого").font(.subheadline.weight(.semibold))
                Spacer()
                Text(CJLogic.money(o.total)).font(.subheadline.weight(.semibold))
            }
            .foregroundColor(Brand.text)
            if let p = o.payment, !p.isEmpty {
                Text("Оплата: \(CJLogic.payWords[p] ?? p)").font(.caption).foregroundColor(Brand.muted)
            }
        }
    }

    // ── Скопировать время (для поиска по видеокамерам) ──────────────────────
    private var copyButton: some View {
        Button {
            copyTime()
        } label: {
            Label(copyTitle, systemImage: copied ? "checkmark" : "video")
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
        }
        .buttonStyle(.bordered)
        .tint(Brand.accent)
        .accessibilityHint("Время начала и конца чека — для поиска по видеокамерам")
    }

    private func copyTime() {
        UIPasteboard.general.string = CJLogic.copyText(shown)
        copied = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            copied = false
        }
    }
}

// ── Строка чека «Было» / «Стало» ────────────────────────────────────────────
struct CJReceiptRow {
    enum Mark { case plain, removed, reduced, increased, price, added }
    let name: String
    let qtyText: String
    let sum: Decimal?
    let mark: Mark

    /// Левая колонка «Было»: строка с q0.
    init(before l: CJLine) {
        name = l.n ?? ""
        qtyText = "\(CJLogic.qty(l.q0)) × \(CJLogic.money(l.pr0))"
        sum = l.s0
        mark = .plain
    }

    /// Правая колонка «Стало» (rightRow кабинета); nil — строки в «Стало» нет.
    init?(after l: CJLine) {
        name = l.n ?? ""
        switch l.st {
        case "removed":
            qtyText = "\(CJLogic.qty(l.q0)) × \(CJLogic.money(l.pr0))"
            sum = l.s0
            mark = .removed
        case "reduced", "increased":
            guard l.q1 != nil else { return nil }
            qtyText = "\(CJLogic.qty(l.q1)) (было \(CJLogic.qty(l.q0))) × \(CJLogic.money(l.pr1))"
            sum = l.s1
            mark = l.st == "reduced" ? .reduced : .increased
        case "price":
            guard l.q1 != nil else { return nil }
            qtyText = "\(CJLogic.qty(l.q1)) × \(CJLogic.money(l.pr1)) (было \(CJLogic.money(l.pr0)))"
            sum = l.s1
            mark = .price
        case "added":
            guard l.q1 != nil else { return nil }
            qtyText = "\(CJLogic.qty(l.q1)) × \(CJLogic.money(l.pr1))"
            sum = l.s1
            mark = .added
        default:
            guard l.q1 != nil else { return nil }
            qtyText = "\(CJLogic.qty(l.q1)) × \(CJLogic.money(l.pr1))"
            sum = l.s1
            mark = .plain
        }
    }
}

struct CJReceiptCard: View {
    let title: String
    let subtitle: String
    let rows: [CJReceiptRow]
    let total: Decimal?
    let small: String?

    var body: some View {
        SectionCard {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline).foregroundColor(Brand.text)
                if !subtitle.isEmpty {
                    Text(subtitle).font(.caption).foregroundColor(Brand.muted)
                }
            }
            if rows.isEmpty {
                Text("чек пуст").font(.subheadline).foregroundColor(Brand.muted)
            } else {
                ForEach(Array(rows.enumerated()), id: \.offset) { pair in
                    row(pair.element)
                }
            }
            Divider()
            HStack(alignment: .firstTextBaseline) {
                Text("Итого: \(CJLogic.money(total))")
                    .font(.subheadline.weight(.bold))
                    .foregroundColor(Brand.text)
                Spacer()
                if let small {
                    Text(small).font(.caption.weight(.semibold)).foregroundColor(Brand.red)
                }
            }
        }
    }

    private func row(_ r: CJReceiptRow) -> some View {
        let color: Color = r.mark == .removed ? Brand.red : (r.mark == .added ? Brand.green : Brand.text)
        let bg: Color = {
            switch r.mark {
            case .removed: return Brand.red.opacity(0.10)
            case .reduced, .price: return SR.warning.opacity(0.18)
            case .added, .increased: return Brand.green.opacity(0.12)
            case .plain: return Color.clear
            }
        }()
        return VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
                Text(r.name)
                    .font(.subheadline)
                    .strikethrough(r.mark == .removed)
                    .foregroundColor(color)
                Spacer()
                Text(CJLogic.money(r.sum))
                    .font(.subheadline.weight(.semibold))
                    .strikethrough(r.mark == .removed)
                    .foregroundColor(color)
            }
            HStack(spacing: 6) {
                Text(r.qtyText).font(.caption).foregroundColor(Brand.muted)
                if r.mark == .removed {
                    StatusBadge(text: "удалено", color: Brand.red)
                } else if r.mark == .added {
                    StatusBadge(text: "добавлено", color: Brand.green)
                }
            }
        }
        .padding(.vertical, 3)
        .padding(.horizontal, 4)
        .background(bg)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}
