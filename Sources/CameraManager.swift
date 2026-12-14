import Combine
import AVFoundation
import Photos
import UIKit
import CoreImage

final class CameraManager: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "com.tafin.silentcamera.session")
    private let videoOutput = AVCaptureVideoDataOutput()
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    private var videoDevice: AVCaptureDevice?
    private var baseZoomFactor: CGFloat = 1.0
    private var shouldCaptureNextFrame = false
    private let captureLock = NSLock()

    @Published var isAuthorized = false
    @Published var minDisplayZoom: CGFloat = 0.5
    @Published var maxDisplayZoom: CGFloat = 5.0
    @Published var currentDisplayZoom: CGFloat = 1.0
    @Published var savedCount: Int = 0

    override init() {
        super.init()
        checkPermissionsAndSetup()
    }

    func checkPermissionsAndSetup() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            DispatchQueue.main.async { self.isAuthorized = true }
            requestPhotoPermission()
            sessionQueue.async { self.configureSession() }
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                DispatchQueue.main.async { self.isAuthorized = granted }
                if granted {
                    self.requestPhotoPermission()
                    self.sessionQueue.async { self.configureSession() }
                }
            }
        default:
            DispatchQueue.main.async { self.isAuthorized = false }
        }
    }

    private func requestPhotoPermission() {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { _ in }
    }

    private func configureSession() {
        session.beginConfiguration()
        session.sessionPreset = .photo

        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInTripleCamera, .builtInDualWideCamera, .builtInWideAngleCamera],
            mediaType: .video,
            position: .back
        )

        guard let device = discovery.devices.first else {
            session.commitConfiguration()
            return
        }
        self.videoDevice = device

        if (device.deviceType == .builtInTripleCamera || device.deviceType == .builtInDualWideCamera),
           let switchOver = device.virtualDeviceSwitchOverVideoFactors.first {
            let base = CGFloat(truncating: switchOver)
            self.baseZoomFactor = base
            let minZ = max(0.5, device.minAvailableVideoZoomFactor / base)
            let maxZ = min(5.0, device.maxAvailableVideoZoomFactor / base)
            DispatchQueue.main.async {
                self.minDisplayZoom = (minZ * 10).rounded() / 10
                self.maxDisplayZoom = (maxZ * 10).rounded() / 10
            }
        } else {
            self.baseZoomFactor = 1.0
            let maxZ = min(5.0, device.maxAvailableVideoZoomFactor)
            DispatchQueue.main.async {
                self.minDisplayZoom = 1.0
                self.maxDisplayZoom = (maxZ * 10).rounded() / 10
            }
        }

        do {
            let input = try AVCaptureDeviceInput(device: device)
            if session.canAddInput(input) {
                session.addInput(input)
            }
        } catch {
            session.commitConfiguration()
            return
        }

        videoOutput.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ]
        videoOutput.alwaysDiscardsLateVideoFrames = true
        videoOutput.setSampleBufferDelegate(self, queue: sessionQueue)

        if session.canAddOutput(videoOutput) {
            session.addOutput(videoOutput)
            if let connection = videoOutput.connection(with: .video) {
                if #available(iOS 17.0, *) {
                    if connection.isVideoRotationAngleSupported(90) {
                        connection.videoRotationAngle = 90
                    }
                } else {
                    if connection.isVideoOrientationSupported {
                        connection.videoOrientation = .portrait
                    }
                }
            }
        }

        session.commitConfiguration()
        session.startRunning()
        setZoom(1.0)
    }

    func setZoom(_ displayZoom: CGFloat) {
        let clamped = min(maxDisplayZoom, max(minDisplayZoom, (displayZoom * 10).rounded() / 10))
        DispatchQueue.main.async {
            self.currentDisplayZoom = clamped
        }
        sessionQueue.async {
            guard let device = self.videoDevice else { return }
            let targetFactor = min(
                device.maxAvailableVideoZoomFactor,
                max(device.minAvailableVideoZoomFactor, clamped * self.baseZoomFactor)
            )
            do {
                try device.lockForConfiguration()
                device.videoZoomFactor = targetFactor
                device.unlockForConfiguration()
            } catch {}
        }
    }

    func captureSilentPhoto() {
        captureLock.lock()
        shouldCaptureNextFrame = true
        captureLock.unlock()
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        captureLock.lock()
        let capture = shouldCaptureNextFrame
        if capture {
            shouldCaptureNextFrame = false
        }
        captureLock.unlock()

        guard capture, let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        guard let cgImage = ciContext.createCGImage(ciImage, from: ciImage.extent) else { return }
        let uiImage = UIImage(cgImage: cgImage)
        guard let jpegData = uiImage.jpegData(compressionQuality: 0.92) else { return }

        PHPhotoLibrary.shared().performChanges({
            let request = PHAssetCreationRequest.forAsset()
            request.addResource(with: .photo, data: jpegData, options: nil)
        }) { success, _ in
            if success {
                DispatchQueue.main.async {
                    self.savedCount += 1
                }
            }
        }
    }

    func startSession() {
        sessionQueue.async {
            if !self.session.isRunning {
                self.session.startRunning()
            }
        }
    }

    func stopSession() {
        sessionQueue.async {
            if self.session.isRunning {
                self.session.stopRunning()
            }
        }
    }
}
