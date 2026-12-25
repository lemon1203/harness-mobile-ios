import SwiftUI
import UIKit
import AVFoundation

/// AI Hub 配对二维码相机视图（AVFoundation）。只识别 `dshpair://` 开头的 QR，回传原文后立刻停 session；
/// 不打印二维码内容、票据或任何凭据。权限拒绝/相机不可用通过 `onError` 在主线程给出中文提示。
struct AIHubQRScannerView: UIViewControllerRepresentable {
    let onCode: (String) -> Void
    let onError: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context: Context) -> AIHubQRScannerViewController {
        let controller = AIHubQRScannerViewController()
        controller.onCode = onCode
        controller.onError = onError
        return controller
    }

    func updateUIViewController(_ uiViewController: AIHubQRScannerViewController, context: Context) {
        uiViewController.onCode = onCode
        uiViewController.onError = onError
    }

    static func dismantleUIViewController(_ uiViewController: AIHubQRScannerViewController, coordinator: Coordinator) {
        uiViewController.stopCamera()
    }

    final class Coordinator {}
}

final class AIHubQRScannerViewController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var onCode: ((String) -> Void)?
    var onError: ((String) -> Void)?

    private let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "com.lemon1203.harnessmobile.aihub-qr-session")
    private var previewLayer: AVCaptureVideoPreviewLayer?
    /// 只在 sessionQueue 上读写。
    private var configured = false
    /// 只在主线程读写。
    private var isPreparing = false
    private var didReportCode = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        prepareCamera()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopCamera()
    }

    deinit {
        let session = session
        sessionQueue.async {
            if session.isRunning { session.stopRunning() }
        }
    }

    func stopCamera() {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            if self.session.isRunning { self.session.stopRunning() }
        }
    }

    private func prepareCamera() {
        guard previewLayer == nil, !isPreparing else { return }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            configureAndStart()
        case .notDetermined:
            isPreparing = true
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.isPreparing = false
                    if granted {
                        self.configureAndStart()
                    } else {
                        self.report("未获得相机权限，请在系统设置中允许 Harness Mobile 使用相机后再扫码。")
                    }
                }
            }
        case .denied, .restricted:
            report("相机权限被拒绝或受限，请在系统设置中允许访问相机后再扫码。")
        @unknown default:
            report("当前设备无法使用相机扫码。")
        }
    }

    private func configureAndStart() {
        guard previewLayer == nil else { return }
        let preview = AVCaptureVideoPreviewLayer(session: session)
        preview.videoGravity = .resizeAspectFill
        preview.frame = view.bounds
        view.layer.insertSublayer(preview, at: 0)
        previewLayer = preview

        // 配置与 startRunning 都在专用串行队列上，不阻塞主线程。
        sessionQueue.async { [weak self] in
            guard let self else { return }
            if !self.configured {
                self.session.beginConfiguration()
                var failure: String?
                if let device = AVCaptureDevice.default(for: .video) {
                    do {
                        let input = try AVCaptureDeviceInput(device: device)
                        if self.session.canAddInput(input) {
                            self.session.addInput(input)
                        } else {
                            failure = "无法启动相机输入，请检查相机是否被其他应用占用。"
                        }
                    } catch {
                        failure = "无法打开相机，请稍后重试。"
                    }
                } else {
                    failure = "当前设备没有可用相机，无法扫码配对。"
                }

                if failure == nil {
                    let output = AVCaptureMetadataOutput()
                    if self.session.canAddOutput(output) {
                        self.session.addOutput(output)
                        output.setMetadataObjectsDelegate(self, queue: .main)
                        if output.availableMetadataObjectTypes.contains(.qr) {
                            output.metadataObjectTypes = [.qr]
                        } else {
                            failure = "当前相机不支持二维码识别。"
                        }
                    } else {
                        failure = "无法启动二维码识别，请稍后重试。"
                    }
                }
                self.session.commitConfiguration()
                if let failure {
                    self.configured = false
                    self.report(failure)
                    return
                }
                self.configured = true
            }
            if !self.session.isRunning {
                self.session.startRunning()
            }
        }
    }

    private func report(_ message: String) {
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.didReportCode else { return }
            self.onError?(message)
        }
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput,
                        didOutput metadataObjects: [AVMetadataObject],
                        from connection: AVCaptureConnection) {
        guard !didReportCode else { return }
        for object in metadataObjects {
            guard let qr = object as? AVMetadataMachineReadableCodeObject,
                  qr.type == .qr,
                  let value = qr.stringValue,
                  value.lowercased().hasPrefix("dshpair://") else { continue }
            didReportCode = true
            stopCamera()
            onCode?(value)
            return
        }
    }
}
