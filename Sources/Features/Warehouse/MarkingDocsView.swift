import SwiftUI

// ============================================================================
//  Круг В, п. 8: «Честный ЗНАК» → «Документы» — только просмотр
//  (GET marking/documents?group=…) и «Обновить статус» у документа, который
//  проверяет ЧЗ (POST marking/documents/{id}/refresh). Подписать, отправить,
//  отменить и создать вывод из оборота — в кабинете (электронная подпись).
// ============================================================================

struct MarkingDocsTab: View {
    @ObservedObject var vm: MarkingModel
    let openCabinet: (String) -> Void

    private static let groups: [(code: String, title: String)] = [
        ("queue", "Очередь на подпись"), ("active", "Идут в ЧЗ"), ("done", "Готово"),
        ("problem", "Проблемы"), ("all", "Все"),
    ]

    var body: some View {
        VStack(spacing: 0) {
            chips
            List {
                MarkingStatusSection(vm: vm, openCabinet: openCabinet)
                docsSection
                footerSection
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .refreshable {
                await vm.loadDocs()
                await vm.loadState()
            }
        }
        .task { if vm.docsState != .loaded { await vm.loadDocs() } }
    }

    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(MarkingDocsTab.groups, id: \.code) { g in
                    FilterChip(title: g.title, selected: vm.docsGroup == g.code) {
                        select(g.code)
                    }
                    .accessibilityAddTraits(vm.docsGroup == g.code ? .isSelected : [])
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
        }
    }

    @ViewBuilder
    private var docsSection: some View {
        if vm.docs.isEmpty {
            Section {
                switch vm.docsState {
                case .failed(let msg):
                    ErrorBanner(message: msg, retry: { Task { await vm.loadDocs() } })
                case .loaded:
                    EmptyState(icon: "doc.text", title: vm.docsGroup == "queue" ? "Очередь пуста" : "Документов нет")
                default:
                    HStack {
                        Spacer()
                        ProgressView()
                        Spacer()
                    }
                    .padding(.vertical, 12)
                }
            }
            .listRowBackground(Brand.card)
        } else {
            Section {
                if case .failed(let msg) = vm.docsState {
                    Text("Не обновилось: \(msg)")
                        .font(.footnote.weight(.semibold))
                        .foregroundColor(Brand.red)
                }
                ForEach(vm.docs) { d in
                    docRow(d)
                }
                if vm.docsHasMore {
                    Button {
                        Task { await vm.moreDocs() }
                    } label: {
                        HStack {
                            Spacer()
                            if vm.loadingMoreDocs { ProgressView() } else { Text("Показать ещё") }
                            Spacer()
                        }
                    }
                    .font(.footnote.weight(.semibold))
                }
            }
            .listRowBackground(Brand.card)
        }
    }

    private var footerSection: some View {
        Section {
            Text("Подписать, отправить, отменить и создать документы вывода из оборота можно в кабинете — нужна электронная подпись (КриптоПро).")
                .font(.footnote)
                .foregroundColor(Brand.muted)
            Button("Открыть в кабинете") { openCabinet("docs") }
                .accessibilityHint(PriceTagsLink.hint)
        }
        .listRowBackground(Brand.card)
    }

    private func docRow(_ d: MarkingDocShort) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("№ \(d.id) · \(d.typeLabel ?? "Документ")")
                .font(.subheadline.weight(.semibold))
                .foregroundColor(Brand.text)
            if let s = d.summary, !s.isEmpty {
                Text(s).font(.caption).foregroundColor(Brand.muted)
            }
            StatusBadge(text: d.statusLabel ?? (d.status ?? ""), color: MarkingKindStyle.color(d.statusKind))
            if let line = dueLine(d) {
                Text(line)
                    .font(.caption.weight(.semibold))
                    .foregroundColor(d.dueState == "overdue" ? Brand.red : (d.dueState == "ok" ? Brand.muted : Brand.amber))
            }
            if let e = d.errorText, !e.isEmpty {
                Text(e).font(.caption).foregroundColor(Brand.red)
            }
            if d.status == "in_progress" {
                Button {
                    refresh(d)
                } label: {
                    if vm.refreshingDoc == d.id {
                        ProgressView()
                    } else {
                        Text("Обновить статус")
                    }
                }
                .buttonStyle(.bordered)
                .disabled(vm.refreshingDoc != nil)
            }
        }
        .padding(.vertical, 3)
    }

    /// «срок: дд.мм.гггг (просрочено|сегодня последний день|до завтра)» — только у документов в очереди.
    private func dueLine(_ d: MarkingDocShort) -> String? {
        guard let due = d.dueDate, !due.isEmpty, d.dueState != nil else { return nil }
        if let label = MarkingLogic.dueLabel(d.dueState) {
            return "срок: \(MarkingLogic.dmy(due)) (\(label))"
        }
        return "срок: \(MarkingLogic.dmy(due))"
    }

    private func select(_ code: String) {
        Task { @MainActor in await vm.selectDocsGroup(code) }
    }

    private func refresh(_ d: MarkingDocShort) {
        Task { @MainActor in await vm.refreshDoc(d) }
    }
}
