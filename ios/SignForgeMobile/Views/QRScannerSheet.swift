// Copyright (c) 2026 Mostafa Elzanaty
// SPDX-License-Identifier: GPL-3.0-or-later

import AVFoundation
import SwiftUI
import UIKit

struct QRScannerSheet: View {
    let l10n: L10n
    let onScanned: (String) -> Void
    @Environment(\.presentationMode) private var presentationMode
    @State private var cameraError: String?

    var body: some View {
        ZStack {
            SFTheme.bg.ignoresSafeArea()

            if let err = cameraError {
                VStack {
                    HStack {
                        Spacer()
                        Button {
                            presentationMode.wrappedValue.dismiss()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 15, weight: .medium))
                                .foregroundColor(SFTheme.textPrimary)
                                .frame(width: 36, height: 36)
                                .background(SFTheme.surfaceRaised)
                                .clipShape(Circle())
                        }
                    }
                    .padding(16)

                    Spacer()

                    VStack(spacing: 14) {
                        Image(systemName: "camera")
                            .font(.system(size: 32, weight: .regular))
                            .foregroundColor(SFTheme.textSecondary)
                        Text(err)
                            .font(.system(size: 14, weight: .regular))
                            .foregroundColor(SFTheme.textSecondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 24)
                        Button {
                            presentationMode.wrappedValue.dismiss()
                        } label: {
                            Text(l10n.t("إغلاق", "Close"))
                        }
                        .buttonStyle(SFSecondaryButtonStyle(height: 44))
                        .frame(maxWidth: 180)
                    }

                    Spacer()
                }
            } else {
                QRCameraPreview(
                    l10n: l10n,
                    onCodeDetected: { value in
                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                        onScanned(value)
                        presentationMode.wrappedValue.dismiss()
                    },
                    onError: { msg in
                        cameraError = msg
                    }
                )
                .ignoresSafeArea()

                VStack {
                    HStack {
                        Spacer()
                        Button {
                            presentationMode.wrappedValue.dismiss()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 15, weight: .medium))
                                .foregroundColor(SFTheme.textPrimary)
                                .frame(width: 36, height: 36)
                                .background(SFTheme.deepest.opacity(0.8))
                                .clipShape(Circle())
                        }
                    }
                    .padding(16)

                    Spacer()

                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(SFTheme.textPrimary, lineWidth: 2)
                        .frame(width: 240, height: 240)

                    Spacer()

                    Text(l10n.t("وجّه الكاميرا نحو كود QR في SignForge PC", "Point camera at the SignForge PC Companion QR"))
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(SFTheme.textPrimary)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(SFTheme.deepest.opacity(0.85))
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .padding(.bottom, 32)
                }
            }
        }
    }
}

private struct QRCameraPreview: UIViewControllerRepresentable {
    let l10n: L10n
    let onCodeDetected: (String) -> Void
    let onError: (String) -> Void

    func makeUIViewController(context: Context) -> QRScannerViewController {
        let vc = QRScannerViewController()
        vc.l10n = l10n
        vc.onCodeDetected = onCodeDetected
        vc.onError = onError
        return vc
    }

    func updateUIViewController(_ uiViewController: QRScannerViewController, context: Context) {}
}

private final class QRScannerViewController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var l10n: L10n = L10n(lang: .en)
    var onCodeDetected: ((String) -> Void)?
    var onError: ((String) -> Void)?

    private let captureSession = AVCaptureSession()
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private var didEmit = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        let deniedMsg = l10n.t(
            "تم رفض صلاحية الكاميرا. فعّل الوصول للكاميرا لتطبيق SignForge من إعدادات الآيفون.",
            "Camera permission denied. Enable Camera access for SignForge in iOS Settings."
        )

        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            configureCamera()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                DispatchQueue.main.async {
                    if granted {
                        self?.configureCamera()
                    } else {
                        self?.onError?(deniedMsg)
                    }
                }
            }
        default:
            onError?(deniedMsg)
        }
    }

    private func configureCamera() {
        guard let device = AVCaptureDevice.default(for: .video) else {
            onError?(l10n.t("الكاميرا غير متوفرة على هذا الجهاز.", "Camera not available on this device."))
            return
        }

        do {
            let input = try AVCaptureDeviceInput(device: device)
            if captureSession.canAddInput(input) {
                captureSession.addInput(input)
            }
        } catch {
            onError?(l10n.t("تعذر تشغيل الكاميرا: \(error.localizedDescription)", "Camera access failed: \(error.localizedDescription)"))
            return
        }

        let output = AVCaptureMetadataOutput()
        if captureSession.canAddOutput(output) {
            captureSession.addOutput(output)
            output.setMetadataObjectsDelegate(self, queue: DispatchQueue.main)
            output.metadataObjectTypes = [.qr]
        }

        let layer = AVCaptureVideoPreviewLayer(session: captureSession)
        layer.videoGravity = .resizeAspectFill
        layer.frame = view.layer.bounds
        view.layer.addSublayer(layer)
        previewLayer = layer

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.captureSession.startRunning()
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.layer.bounds
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if captureSession.isRunning {
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                self?.captureSession.stopRunning()
            }
        }
    }

    func metadataOutput(
        _ output: AVCaptureMetadataOutput,
        didOutput metadataObjects: [AVMetadataObject],
        from connection: AVCaptureConnection
    ) {
        guard !didEmit,
              let obj = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
              let value = obj.stringValue,
              !value.isEmpty else { return }
        didEmit = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.captureSession.stopRunning()
        }
        onCodeDetected?(value)
    }
}
