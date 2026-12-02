import SwiftUI

// ============================================================================
//  Круг Б: «Движение товара» — GET /api/seller/product-history?product_id=…
//  (право «Склад»): приходы и расходы по документам, продажи и возвраты,
//  списания, инвентаризация, правки карточки и цены, действия кассы. Период —
//  последние 30 дней (по умолчанию сервера), «Показать ещё» по has_more.
// ============================================================================

@MainActor
final class ProductMovesModel: ObservableObject {
    let productId: Int
    @Published var rows: [ProductMoveRow] = []
    @Published var card: ProductMovesCard?
    @Published var state: LoadState = .idle
    @Published var hasMore = false
    @Published var loadingMore = false
    @Published var moreError: String?
    private var page = 1

    init(productId: Int) { self.productId = productId }

    func load() async {
        if rows.isEmpty { state = .loading }
        do {
            let p = try await API.shared.productMoves(productId: productId, page: 1)
            rows = p.items ?? []
            card = p.product
            hasMore = p.hasMore == true
            page = 1
            state = .loaded
        } catch is CancellationError {
            if state == .loading { state = .idle }
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    func loadMore() async {
        guard hasMore, !loadingMore else { return }
        loadingMore = true; defer { loadingMore = false }
        do {
            let p = try await API.shared.productMoves(productId: productId, page: page + 1)
            rows.append(contentsOf: p.items ?? [])
            hasMore = p.hasMore == true
            page += 1
            moreError = nil
        } catch is CancellationError {
        } catch {
            moreError = error.localizedDescription
        }
    }
}

struct ProductMovesView: View {
    let name: String
    @StateObject private var vm: ProductMovesModel

    init(productId: Int, name: String) {
        self.name = name
        _vm = StateObject(wrappedValue: ProductMovesModel(productId: productId))
    }

    var body: some View {
        List {
            if let c = vm.card, let q = c.stockQty {
                Section {
                    InfoRow(label: "Остаток сейчас", value: "\(QtyFmt.qty(q)) \(c.unit ?? "")")
                }
                .listRowBackground(Brand.card)
            }
            Section {
                ForEach(vm.rows) { r in
                    row(r)
                }
                if vm.loadingMore {
                    HStack { Spacer(); ProgressView(); Spacer() }
                } else if let e = vm.moreError {
                    Button { Task { await vm.loadMore() } } label: {
                        Text("Не загрузилось: \(e) · Повторить").font(.footnote).foregroundColor(Brand.red)
                    }
                } else if vm.hasMore {
                    Button("Показать ещё") { Task { await vm.loadMore() } }
                        .font(.footnote.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
            } header: {
                if !vm.rows.isEmpty { Text(name.isEmpty ? "За 30 дней" : "\(name) · за 30 дней") }
            }
            .listRowBackground(Brand.card)
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Brand.bg.ignoresSafeArea())
        .navigationTitle("Движение товара")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await vm.load() }
        .listState(vm.state, isEmpty: vm.rows.isEmpty,
                   emptyIcon: "clock.arrow.circlepath", emptyTitle: "За 30 дней движений нет",
                   emptySubtitle: name.isEmpty ? nil : name,
                   retry: { Task { await vm.load() } })
        .task { if vm.state != .loaded { await vm.load() } }
    }

    private func row(_ r: ProductMoveRow) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(r.kindLabel ?? r.kind ?? "—").font(.subheadline.weight(.medium)).foregroundColor(Brand.text)
                Spacer()
                if let q = r.qty, q != 0 {
                    Text("\(q > 0 ? "+" : "")\(QtyFmt.qty(q)) \(r.unit ?? "")")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(q > 0 ? Brand.green : Brand.red)
                }
            }
            Text(details(r)).font(.caption).foregroundColor(Brand.muted)
            if let ch = r.changes, !ch.isEmpty {
                ForEach(Array(ch.enumerated()), id: \.offset) { pair in
                    Text("\(pair.element.label ?? "Поле"): \(pair.element.before ?? "—") → \(pair.element.after ?? "—")")
                        .font(.caption2).foregroundColor(Brand.muted)
                }
            }
            if let n = r.note, !n.isEmpty {
                Text(n).font(.caption2).foregroundColor(Brand.muted)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    /// Дата · остаток после · документ/заказ · кто · откуда.
    private func details(_ r: ProductMoveRow) -> String {
        var parts: [String] = [DateFmt.short(r.at)]
        if let b = r.balanceAfter { parts.append("остаток \(QtyFmt.qty(b))") }
        if let d = r.document {
            let t = [d.typeLabel ?? "", d.number ?? ""].filter { !$0.isEmpty }.joined(separator: " ")
            if !t.isEmpty { parts.append(t) }
        } else if let o = r.orderNumber {
            parts.append("заказ №\(o)")
        }
        if let w = r.warehouse, !w.isEmpty { parts.append(w) }
        if let a = r.actorName, !a.isEmpty { parts.append(a) }
        if let c = r.channel, !c.isEmpty { parts.append(c) }
        return parts.joined(separator: " · ")
    }
}
