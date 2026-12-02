import SwiftUI
import UIKit

// ============================================================================
//  ЭДО: сверка кодов маркировки с фактом — POST /documents/{id}/scan,
//  GET /documents/{id}/code-diffs. Коды — камерой (EdoCodeScannerScreen),
//  вручную или Bluetooth-сканером (поле ввода, Enter). Очередь: каждый код
//  уходит один раз; не ушедшее при обрыве остаётся и уходит повтором.
// ============================================================================

@MainActor
final class EdoScanModel: ObservableObject {
    let docId: Int
    @Published var summary: EdoCodeSummary?
    @Published var lastMessage: String?
    @Published var lastIsError = false
    @Published private(set) var unsent = 0
    @Published private(set) var sending = false
    @Published var diffs: EdoCodeDiffs?
    @Published private(set) var resetting = false
    private var queue = EdoLogic.ScanQueue()
    private var flushTask: Task<Void, Never>?

    init(docId: Int, summary: EdoCodeSummary?) {
        self.docId = docId
        self.summary = summary
    }

    @discardableResult
    func add(_ raw: String) -> EdoLogic.ScanQueue.AddResult {
        let r = queue.add(raw)
        switch r {
        case .queued:
            unsent = queue.pending.count
            scheduleFlush()
        case .repeated:
            say("Этот код уже отсканирован", error: false)
        case .invalid:
            say("Это не код маркировки", error: true)
        }
        return r
    }

    /// Вставленный список (по одному коду в строке).
    func addList(_ text: String) {
        for line in text.components(separatedBy: .newlines) {
            let t = line.trimmingCharacters(in: .whitespaces)
            if !t.isEmpty { _ = queue.add(t) }
        }
        unsent = queue.pending.count
        scheduleFlush()
    }

    func retry() { scheduleFlush() }

    private func scheduleFlush() {
        guard flushTask == nil, !queue.isEmpty else { return }
        let t: Task<Void, Never> = Task { [weak self] in
            // Сканер шлёт коды очередями — копим 0,25 с и отправляем пачкой (как кабинет).
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard let self else { return }
            await self.flushLoop()
        }
        flushTask = t
    }

    private func flushLoop() async {
        while !queue.isEmpty {
            let batch = queue.take(max: 500)
            sending = true
            do {
                let r = try await API.shared.edoScan(id: docId, codes: batch)
                sending = false
                unsent = queue.pending.count
                apply(r)
            } catch {
                sending = false
                queue.putBack(batch)
                unsent = queue.pending.count
                say(SellerNewErrors.text(error) + ". Коды не потеряны — нажмите «повторить».", error: true)
                flushTask = nil
                return
            }
        }
        flushTask = nil
        await loadDiffs()
    }

    private func apply(_ r: EdoScanResult) {
        if let s = r.summary { summary = s }
        let accepted = r.accepted ?? 0
        if let u = r.unknown.first {
            say("Лишний код: " + String(u.prefix(40)), error: true)
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
        } else if accepted > 0 {
            say(accepted == 1 ? "Код найден" : "Найдено кодов: \(accepted)", error: false)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        } else if (r.duplicates ?? 0) > 0 {
            say("Этот код уже отсканирован", error: false)
        }
    }

    func loadDiffs() async {
        if let d = try? await API.shared.edoCodeDiffs(id: docId) { diffs = d }
    }

    /// «Сбросить сверку»: все отметки и лишние коды стираются на сервере.
    func reset() async {
        guard !resetting, !sending else { return }
        resetting = true
        defer { resetting = false }
        do {
            let r = try await API.shared.edoScanReset(id: docId)
            queue.reset()
            unsent = 0
            if let s = r.summary { summary = s }
            lastMessage = nil
            await loadDiffs()
        } catch is CancellationError {
        } catch {
            say(SellerNewErrors.text(error), error: true)
        }
    }

    private func say(_ text: String, error: Bool) {
        lastMessage = text
        lastIsError = error
    }
}

/// Окно «Сверка кодов маркировки».
struct EdoCodesSheet: View {
    @StateObject private var model: EdoScanModel
    @Environment(\.dismiss) private var dismiss
    @State private var showCamera = false
    @State private var manual = ""
    @State private var pasted = ""
    @State private var confirmReset = false
    @FocusState private var manualFocused: Bool

    init(docId: Int, summary: EdoCodeSummary?) {
        _model = StateObject(wrappedValue: EdoScanModel(docId: docId, summary: summary))
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("Отсканируйте коды товара, который приехал. Подпись УПД переводит коды вам — лишнее или недостающее лучше увидеть до неё.")
                        .font(.footnote)
                        .foregroundColor(Brand.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(EdoLogic.summaryText(model.summary))
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(Brand.text)
                        .fixedSize(horizontal: false, vertical: true)
                    if let m = model.lastMessage {
                        Text(m)
                            .font(.footnote)
                            .foregroundColor(model.lastIsError ? Brand.red : Brand.green)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if model.unsent > 0 && !model.sending {
                        Button("Не отправлено: \(model.unsent) — повторить") { model.retry() }
                    }
                    if model.sending {
                        HStack { ProgressView(); Text("Отправляем…").font(.footnote).foregroundColor(Brand.muted) }
                    }
                }
                .listRowBackground(Brand.card)

                Section {
                    Button { showCamera = true } label: {
                        Label("Сканировать камерой", systemImage: "barcode.viewfinder")
                    }
                    TextField("Ввести код вручную", text: $manual)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($manualFocused)
                        .submitLabel(.done)
                        .onSubmit { submitManual() }
                        .accessibilityHint("Bluetooth-сканер введёт код сам и нажмёт Enter")
                } footer: {
                    Text("Bluetooth-сканер штрихкодов тоже подойдёт: поставьте курсор в поле и сканируйте.")
                }
                .listRowBackground(Brand.card)

                Section {
                    TextEditor(text: $pasted)
                        .frame(minHeight: 70)
                        .accessibilityLabel("Список кодов, по одному в строке")
                    Button("Проверить список") {
                        model.addList(pasted)
                        pasted = ""
                    }
                    .disabled(pasted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } header: {
                    Text("Или вставьте список кодов (по одному в строке)")
                }
                .listRowBackground(Brand.card)

                diffSections

                Section {
                    Button("Сбросить сверку", role: .destructive) { confirmReset = true }
                        .disabled(model.resetting || model.sending)
                }
                .listRowBackground(Brand.card)
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Brand.bg.ignoresSafeArea())
            .navigationTitle("Сверка кодов маркировки")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Готово") { dismiss() }
                }
            }
            .task { await model.loadDiffs() }
            .fullScreenCover(isPresented: $showCamera) {
                EdoCodeScannerScreen(model: model)
            }
            .confirmationDialog("Сбросить сверку?", isPresented: $confirmReset, titleVisibility: .visible) {
                Button("Сбросить", role: .destructive) { resetNow() }
                Button("Отмена", role: .cancel) {}
            } message: {
                Text("Все отметки «отсканировано» и список лишних кодов будут стёрты.")
            }
        }
    }

    @ViewBuilder
    private var diffSections: some View {
        if let d = model.diffs, !d.extra.isEmpty {
            Section {
                ForEach(Array(d.extra.prefix(200).enumerated()), id: \.offset) { _, c in
                    Text(c).font(.caption.monospaced()).foregroundColor(Brand.text).textSelection(.enabled)
                }
            } header: {
                Text("Лишние (нет в документе): \(d.extra.count)")
            }
            .listRowBackground(Brand.card)
        }
        if let d = model.diffs, !d.missing.isEmpty, d.missing.count < 200 {
            Section {
                ForEach(Array(d.missing.enumerated()), id: \.offset) { _, c in
                    Text("п.\(c.lineNo ?? 0) · \(c.cis ?? "")")
                        .font(.caption.monospaced())
                        .foregroundColor(Brand.text)
                        .textSelection(.enabled)
                }
            } header: {
                Text("Не нашлись: \(d.missing.count)")
            }
            .listRowBackground(Brand.card)
        }
    }

    private func submitManual() {
        let v = manual.trimmingCharacters(in: .whitespacesAndNewlines)
        manual = ""
        if !v.isEmpty { model.add(v) }
        // Bluetooth-сканер: курсор остаётся в поле для следующего кода.
        manualFocused = true
    }

    private func resetNow() {
        Task { @MainActor in await model.reset() }
    }
}
