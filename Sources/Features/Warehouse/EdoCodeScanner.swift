import SwiftUI
import UIKit
import AVFoundation
import VisionKit
import Vision

// ============================================================================
//  ЭДО: камера для сверки кодов маркировки (DataMatrix «Честного знака»).
//  Общий сканер (Components/BarcodeScanner.swift) закрывается после первого кода
//  и из DataMatrix оставляет только штрихкод (GTIN) — для сверки нужен ВЕСЬ код
//  с серийным номером и много кодов подряд. Здесь те же системные средства
//  (VisionKit DataScanner, запасной путь — AVFoundation), без новых библиотек:
//  только DataMatrix, непрерывно, сырой код уходит в onCode. Разрешение камеры
//  и фонарик — общие (BarcodeScannerModel, BarcodeTorch).
// ============================================================================

final class EdoCodeScannerController: UIViewController, DataScannerViewControllerDelegate, AVCaptureMetadataOutputObjectsDelegate {
    /// Прочитан код (сырой, как отдал сканер). Главный поток.
    var onCode: ((String) -> Void)?
    var onNotice: ((String) -> Void)?

    /// Один и тот же код в кадре читается много раз — повтор не чаще раза в 2 с.
    private var lastSeen: [String: TimeInterval] = [:]
    private var started = false

    private var scanner: DataScannerViewController?
    private var session: AVCaptureSession?
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private let sessionQueue = DispatchQueue(label: "ru.marketplace.business.edo.scan")

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if !started {
            started = true
            start()
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stop()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
    }

    private func start() {
        lastSeen = [:]
        if DataScannerViewController.isSupported && DataScannerViewController.isAvailable {
            if startDataScanner() { return }
        }
        startCapture()
    }

    private func stop() {
        if let s = scanner {
            s.stopScanning()
            s.willMove(toParent: nil)
            s.view.removeFromSuperview()
            s.removeFromParent()
        }
        scanner = nil
        if let running = session {
            sessionQueue.async { running.stopRunning() }
        }
        previewLayer?.removeFromSuperlayer()
        previewLayer = nil
        session = nil
        started = false
    }

    // ── VisionKit ────────────────────────────────────────────────────────────
    private func startDataScanner() -> Bool {
        let vc = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.dataMatrix])],
            qualityLevel: .accurate,
            recognizesMultipleItems: true,
            isHighlightingEnabled: true)
        vc.delegate = self
        addChild(vc)
        vc.view.frame = view.bounds
        vc.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(vc.view)
        vc.didMove(toParent: self)
        do {
            try vc.startScanning()
        } catch {
            vc.willMove(toParent: nil)
            vc.view.removeFromSuperview()
            vc.removeFromParent()
            return false
        }
        scanner = vc
        return true
    }

    func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
        for item in addedItems {
            guard case .barcode(let b) = item, let payload = b.payloadStringValue else { continue }
            feed(payload)
        }
    }

    // ── AVFoundation (запасной путь) ─────────────────────────────────────────
    private func startCapture() {
        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device) else {
            onNotice?("Не удалось включить камеру. Закройте другие приложения, которые ею пользуются, и откройте сканер снова.")
            return
        }
        let newSession = AVCaptureSession()
        guard newSession.canAddInput(input) else {
            onNotice?("Не удалось включить камеру. Закройте другие приложения, которые ею пользуются, и откройте сканер снова.")
            return
        }
        newSession.addInput(input)
        let output = AVCaptureMetadataOutput()
        guard newSession.canAddOutput(output) else { return }
        newSession.addOutput(output)
        output.setMetadataObjectsDelegate(self, queue: DispatchQueue.main)
        // Типы — после addOutput: до этого availableMetadataObjectTypes пуст.
        if output.availableMetadataObjectTypes.contains(.dataMatrix) {
            output.metadataObjectTypes = [.dataMatrix]
        }
        let layer = AVCaptureVideoPreviewLayer(session: newSession)
        layer.videoGravity = .resizeAspectFill
        layer.frame = view.bounds
        view.layer.insertSublayer(layer, at: 0)
        previewLayer = layer
        session = newSession
        sessionQueue.async { newSession.startRunning() }
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject], from connection: AVCaptureConnection) {
        for object in metadataObjects {
            guard let code = object as? AVMetadataMachineReadableCodeObject,
                  code.type == .dataMatrix, let payload = code.stringValue else { continue }
            feed(payload)
        }
    }

    private func feed(_ raw: String) {
        let now = ProcessInfo.processInfo.systemUptime
        lastSeen = lastSeen.filter { now - $0.value < 2 }
        if lastSeen[raw] != nil { return }
        lastSeen[raw] = now
        onCode?(raw)
    }
}

struct EdoCodeScannerRepresentable: UIViewControllerRepresentable {
    let onCode: (String) -> Void
    var onNotice: ((String) -> Void)? = nil

    func makeUIViewController(context: Context) -> EdoCodeScannerController {
        let vc = EdoCodeScannerController()
        vc.onCode = onCode
        vc.onNotice = onNotice
        return vc
    }

    func updateUIViewController(_ vc: EdoCodeScannerController, context: Context) {
        vc.onCode = onCode
        vc.onNotice = onNotice
    }
}

/// Полноэкранная камера сверки: снизу — итог и результат последнего кода. Закрывается кнопкой.
struct EdoCodeScannerScreen: View {
    @ObservedObject var model: EdoScanModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var camera = BarcodeScannerModel()
    @State private var notice: String?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            cameraContent
            VStack(spacing: 0) {
                HStack {
                    Text("Сверка кодов маркировки")
                        .font(.headline)
                        .foregroundColor(.white)
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button { dismiss() } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 30))
                            .foregroundColor(.white)
                    }
                    .accessibilityLabel("Закрыть")
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                Spacer()
                bottomPanel
            }
        }
        .task { await camera.prepare() }
        .onChange(of: scenePhase) { phase in
            if phase == .active && camera.phase == .denied {
                Task { await camera.prepare() }
            }
        }
        .onDisappear { camera.torchOff() }
    }

    @ViewBuilder
    private var cameraContent: some View {
        switch camera.phase {
        case .checking:
            ProgressView().progressViewStyle(CircularProgressViewStyle(tint: .white))
        case .ready:
            EdoCodeScannerRepresentable(onCode: handle, onNotice: showNotice)
                .ignoresSafeArea()
            Text(notice ?? "Наведите камеру на код маркировки (DataMatrix)")
                .multilineTextAlignment(.center)
                .font(.subheadline.weight(.semibold))
                .foregroundColor(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Color.black.opacity(0.5), in: Capsule())
                .padding(.horizontal, 24)
                .allowsHitTesting(false)
        case .denied:
            VStack(spacing: 16) {
                Text("Нет доступа к камере. Разрешите камеру в настройках, чтобы сканировать коды.")
                    .font(.body)
                    .foregroundColor(.white)
                    .multilineTextAlignment(.center)
                Button("Открыть настройки") { openSettings() }
                    .buttonStyle(.borderedProminent)
                    .tint(Brand.accent)
            }
            .padding(32)
        case .noCamera:
            Text("Камера недоступна на этом устройстве")
                .font(.body)
                .foregroundColor(.white)
                .multilineTextAlignment(.center)
                .padding(32)
        }
    }

    private var bottomPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(EdoLogic.summaryText(model.summary))
                .font(.subheadline.weight(.semibold))
                .foregroundColor(.white)
                .fixedSize(horizontal: false, vertical: true)
            if let m = model.lastMessage {
                Text(m)
                    .font(.subheadline)
                    .foregroundColor(model.lastIsError ? Brand.amber : Brand.green)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.updatesFrequently)
            }
            if model.unsent > 0 && !model.sending {
                Button { model.retry() } label: {
                    Text("Не отправлено: \(model.unsent) — повторить")
                        .font(.subheadline.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(Brand.accent)
            }
            HStack(spacing: 12) {
                if camera.phase == .ready && camera.torchAvailable {
                    Button { camera.toggleTorch() } label: {
                        Label("Фонарик", systemImage: camera.torchOn ? "flashlight.on.fill" : "flashlight.off.fill")
                            .font(.headline)
                            .foregroundColor(.white)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .background(camera.torchOn ? Brand.accent : Color.white.opacity(0.25), in: Capsule())
                    }
                }
                Spacer()
                Button { dismiss() } label: {
                    Text("Готово")
                        .font(.headline)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.borderedProminent)
                .tint(Brand.accent)
            }
        }
        .padding(16)
        .background(Color.black.opacity(0.7))
    }

    private func handle(_ raw: String) {
        model.add(raw)
    }

    private func showNotice(_ text: String) {
        notice = text
    }

    private func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url, options: [:], completionHandler: nil)
        }
    }
}
