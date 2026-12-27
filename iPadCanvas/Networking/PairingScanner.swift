import AVFoundation
import SwiftUI
import VisionKit

/// Decoding only. The caller validates the host, protocol and pairing details.
struct PairingScanner: View {
    let onScan: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @State private var status: Status = .checking

    private enum Status {
        case checking, ready, denied, restricted, unsupported, unavailable, finished
    }

    init(onScan: @escaping (String) -> Void) {
        self.onScan = onScan
    }

    var body: some View {
        NavigationStack {
            Group {
                switch status {
                case .checking, .finished:
                    ProgressView()
                case .ready:
                    CameraReader { payload in
                        guard status == .ready else { return }
                        status = .finished
                        onScan(payload)
                        dismiss()
                    } onFailure: {
                        guard status == .ready else { return }
                        let current = cameraStatus
                        status = current == .ready ? .unavailable : current
                    }
                    .safeAreaInset(edge: .bottom) {
                        Text("请扫描电脑上纸间的 Codex 直连码或工作站码。ChatGPT 远程控制码请用系统相机扫描。")
                            .font(.callout)
                            .multilineTextAlignment(.center)
                            .padding()
                            .frame(maxWidth: .infinity)
                            .background(.regularMaterial)
                    }
                case .denied:
                    ContentUnavailableView {
                        Label("需要相机权限", systemImage: "camera")
                    } description: {
                        Text("请在系统设置中允许此应用使用相机，或返回手动输入配对信息。")
                    } actions: {
                        Button("打开设置") {
                            if let settings = URL(string: UIApplication.openSettingsURLString) {
                                openURL(settings)
                            }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                case .restricted:
                    ContentUnavailableView("相机访问受限", systemImage: "camera.fill",
                        description: Text("请检查屏幕使用时间或设备管理限制，或返回手动输入配对信息。"))
                case .unsupported:
                    ContentUnavailableView("当前设备不支持扫码", systemImage: "qrcode.viewfinder",
                        description: Text("请返回手动输入配对信息。"))
                case .unavailable:
                    ContentUnavailableView {
                        Label("暂时无法启动相机", systemImage: "camera")
                    } description: {
                        Text("请关闭其他正在使用相机的应用，然后重试。")
                    } actions: {
                        Button("重试") { status = cameraStatus }
                    }
                }
            }
            .navigationTitle("扫描电脑配对码")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        status = .finished
                        dismiss()
                    }
                }
            }
        }
        .task(id: scenePhase) {
            guard status != .finished else { return }
            guard scenePhase == .active else { status = .checking; return }
            if DataScannerViewController.isSupported,
               AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined {
                _ = await AVCaptureDevice.requestAccess(for: .video)
            }
            guard !Task.isCancelled, status != .finished else { return }
            status = cameraStatus
        }
    }

    private var cameraStatus: Status {
        guard DataScannerViewController.isSupported else { return .unsupported }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .denied: return .denied
        case .restricted: return .restricted
        case .authorized: return DataScannerViewController.isAvailable ? .ready : .unavailable
        default: return .unavailable
        }
    }
}

private struct CameraReader: UIViewControllerRepresentable {
    let onScan: (String) -> Void
    let onFailure: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(reader: self) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])],
            recognizesMultipleItems: false,
            isHighFrameRateTrackingEnabled: false,
            isHighlightingEnabled: true
        )
        scanner.delegate = context.coordinator
        Task { @MainActor [weak scanner] in
            guard let scanner, let delegate = scanner.delegate as? Coordinator else { return }
            do { try scanner.startScanning() }
            catch { delegate.reader.onFailure() }
        }
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {
        context.coordinator.reader = self
    }

    static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator: Coordinator) {
        scanner.delegate = nil
        scanner.stopScanning()
    }

    @MainActor final class Coordinator: DataScannerViewControllerDelegate {
        var reader: CameraReader
        init(reader: CameraReader) { self.reader = reader }

        func dataScanner(_ scanner: DataScannerViewController, didAdd items: [RecognizedItem],
                         allItems: [RecognizedItem]) {
            for case let .barcode(code) in items {
                guard let payload = code.payloadStringValue, !payload.isEmpty else { continue }
                scanner.delegate = nil
                scanner.stopScanning()
                reader.onScan(payload)
                return
            }
        }

        func dataScanner(_ scanner: DataScannerViewController,
                         becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) {
            reader.onFailure()
        }
    }
}
