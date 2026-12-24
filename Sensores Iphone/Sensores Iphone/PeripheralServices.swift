import Foundation
@preconcurrency import AVFoundation
import UIKit
import SwiftUI

// MARK: - Cámara del iPhone (envía frames JPEG al Mac)
@MainActor
final class CameraService: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    private var session: AVCaptureSession?
    private var currentDevice: AVCaptureDevice?
    private let queue = DispatchQueue(label: "com.sensoresiphone.camera")
    nonisolated(unsafe) private var lastFrameTime: CFAbsoluteTime = 0
    nonisolated(unsafe) var isFrontCamera = false
    nonisolated(unsafe) var selectedDeviceID: String?
    nonisolated(unsafe) var videoOrientation: UIImage.Orientation = .right
    @Published var availableLenses: [(id: String, name: String)] = []
    @Published var latestFrameImage: UIImage?
    @Published var latestJpegData: Data?
    var onFrame: ((Data) -> Void)?

    override init() {
        super.init()
        loadAvailableLenses()
        UIDevice.current.beginGeneratingDeviceOrientationNotifications()
        NotificationCenter.default.addObserver(forName: UIDevice.orientationDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch UIDevice.current.orientation {
                case .landscapeLeft:
                    self.videoOrientation = self.isFrontCamera ? .down : .up
                case .landscapeRight:
                    self.videoOrientation = self.isFrontCamera ? .up : .down
                case .portraitUpsideDown:
                    self.videoOrientation = self.isFrontCamera ? .rightMirrored : .left
                case .portrait:
                    self.videoOrientation = self.isFrontCamera ? .leftMirrored : .right
                default:
                    break
                }
            }
        }
    }

    func loadAvailableLenses() {
        let types: [AVCaptureDevice.DeviceType] = [
            .builtInWideAngleCamera,
            .builtInUltraWideCamera,
            .builtInTelephotoCamera,
            .builtInDualCamera,
            .builtInDualWideCamera,
            .builtInTripleCamera,
            .builtInTrueDepthCamera,
            .builtInLiDARDepthCamera
        ]
        let discovery = AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: .video, position: .unspecified)
        availableLenses = discovery.devices.map { ($0.uniqueID, $0.localizedName) }
    }

    func selectLens(id: String) {
        selectedDeviceID = id
        if let dev = AVCaptureDevice(uniqueID: id) {
            isFrontCamera = (dev.position == .front)
        }
        if session != nil {
            stop()
            start()
        }
    }

    func updateOrientation(gravityX x: Double, gravityY y: Double) {
        if abs(x) > abs(y) && abs(x) > 0.35 {
            if x < 0 {
                videoOrientation = isFrontCamera ? .down : .up
            } else {
                videoOrientation = isFrontCamera ? .up : .down
            }
        } else if y > 0.35 {
            videoOrientation = isFrontCamera ? .rightMirrored : .left
        } else {
            videoOrientation = isFrontCamera ? .leftMirrored : .right
        }
    }

    func switchCamera(front: Bool) {
        isFrontCamera = front
        if session != nil {
            stop()
            start()
        }
    }

    func start() {
        guard session == nil else { return }
        UIDevice.current.beginGeneratingDeviceOrientationNotifications()
        let session = AVCaptureSession()
        session.sessionPreset = .medium

        let position: AVCaptureDevice.Position = isFrontCamera ? .front : .back
        let device: AVCaptureDevice?
        if let selectedDeviceID, let custom = AVCaptureDevice(uniqueID: selectedDeviceID) {
            device = custom
        } else {
            device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position)
        }
        guard let device,
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else { return }
        self.currentDevice = device
        session.addInput(input)

        let output = AVCaptureVideoDataOutput()
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        output.setSampleBufferDelegate(self, queue: queue)
        guard session.canAddOutput(output) else { return }
        session.addOutput(output)

        self.session = session
        nonisolated(unsafe) let s = session
        queue.async { s.startRunning() }
    }

    func setZoom(_ factor: CGFloat) {
        guard let device = currentDevice else { return }
        let clamped = max(1.0, min(factor, min(device.activeFormat.videoMaxZoomFactor, 10.0)))
        try? device.lockForConfiguration()
        device.videoZoomFactor = clamped
        device.unlockForConfiguration()
    }

    func stop() {
        nonisolated(unsafe) let s = session
        session = nil
        queue.async { s?.stopRunning() }
    }

    nonisolated func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let now = CFAbsoluteTimeGetCurrent()
        guard now - lastFrameTime >= 0.065 else { return } // ~15 fps
        lastFrameTime = now

        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        let context = CIContext()
        guard let cgImage = context.createCGImage(ciImage, from: ciImage.extent) else { return }
        let uiImage = UIImage(cgImage: cgImage, scale: 1.0, orientation: videoOrientation)
        guard let jpeg = uiImage.jpegData(compressionQuality: 0.45) else { return }

        Task { @MainActor [weak self] in
            self?.latestFrameImage = uiImage
            self?.latestJpegData = jpeg
            self?.onFrame?(jpeg)
        }
    }
}

// MARK: - Audio del iPhone (Micrófono -> Mac y Altavoz <- Mac)
@MainActor
final class PhoneAudioService: ObservableObject {
    private var engine: AVAudioEngine?
    private var playerNode: AVAudioPlayerNode?
    private let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!

    var onMicData: ((Data) -> Void)?
    var speakerVolume: Float = 1.0 {
        didSet { playerNode?.volume = speakerVolume }
    }
    nonisolated(unsafe) private var isMicRunning = false
    private var isSpeakerRunning = false
    private var tapInstalled = false

    func setMic(active: Bool) {
        isMicRunning = active
        ensureEngine()
    }

    func setSpeaker(active: Bool) {
        isSpeakerRunning = active
        ensureEngine()
        if active {
            playerNode?.play()
        } else {
            playerNode?.pause()
        }
    }

    func playIncomingAudio(_ data: Data) {
        guard isSpeakerRunning else { return }
        ensureEngine()
        guard let playerNode, let engine, engine.isRunning else { return }
        let frameCount = UInt32(data.count / MemoryLayout<Float>.size)
        guard frameCount > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount) else { return }
        buffer.frameLength = frameCount
        data.withUnsafeBytes { raw in
            if let src = raw.bindMemory(to: Float.self).baseAddress,
               let dst = buffer.floatChannelData?[0] {
                dst.update(from: src, count: Int(frameCount))
            }
        }
        playerNode.scheduleBuffer(buffer, completionHandler: nil)
        if !playerNode.isPlaying {
            playerNode.play()
        }
    }

    private func ensureEngine() {
        if engine == nil {
            let session = AVAudioSession.sharedInstance()
            try? session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetooth])
            try? session.setActive(true)

            let eng = AVAudioEngine()
            let player = AVAudioPlayerNode()
            eng.attach(player)
            eng.connect(player, to: eng.mainMixerNode, format: format)
            player.volume = speakerVolume
            self.engine = eng
            self.playerNode = player
        }

        guard let engine else { return }
        if !tapInstalled {
            tapInstalled = true
            let input = engine.inputNode
            let hwFormat = input.outputFormat(forBus: 0)
            let converter = AVAudioConverter(from: hwFormat, to: format)
            input.installTap(onBus: 0, bufferSize: 1024, format: hwFormat) { [weak self] buffer, _ in
                guard let self, self.isMicRunning, let converter else { return }
                let ratio = 16000.0 / hwFormat.sampleRate
                let outCapacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 1
                guard let outBuffer = AVAudioPCMBuffer(pcmFormat: self.format, frameCapacity: outCapacity) else { return }
                var error: NSError?
                var didProvide = false
                converter.reset()
                converter.convert(to: outBuffer, error: &error) { _, outStatus in
                    if didProvide {
                        outStatus.pointee = .noDataNow
                        return nil
                    }
                    didProvide = true
                    outStatus.pointee = .haveData
                    return buffer
                }
                if let ptr = outBuffer.floatChannelData?[0], outBuffer.frameLength > 0 {
                    let data = Data(bytes: ptr, count: Int(outBuffer.frameLength) * MemoryLayout<Float>.size)
                    Task { @MainActor [weak self] in
                        self?.onMicData?(data)
                    }
                }
            }
        }

        if !engine.isRunning {
            engine.prepare()
            try? engine.start()
        }
    }
}

// MARK: - Trackpad a pantalla completa con gestos multitáctiles
struct FullScreenTrackpadView: UIViewRepresentable {
    var onMove: (Double, Double) -> Void
    var onClick: (String) -> Void
    var onScroll: (Double, Double) -> Void
    var onFiveFingerExit: () -> Void

    func makeUIView(context: Context) -> TrackpadTouchView {
        let view = TrackpadTouchView()
        view.onMove = onMove
        view.onClick = onClick
        view.onScroll = onScroll
        view.onFiveFingerExit = onFiveFingerExit
        return view
    }

    func updateUIView(_ uiView: TrackpadTouchView, context: Context) {
        uiView.onMove = onMove
        uiView.onClick = onClick
        uiView.onScroll = onScroll
        uiView.onFiveFingerExit = onFiveFingerExit
    }
}

final class TrackpadTouchView: UIView {
    var onMove: ((Double, Double) -> Void)?
    var onClick: ((String) -> Void)?
    var onScroll: ((Double, Double) -> Void)?
    var onFiveFingerExit: (() -> Void)?

    private var activeTouches: [UITouch: CGPoint] = [:]
    private var touchStartTime: Date?
    private var totalMovement: CGFloat = 0
    private var twoFingerHoldTimer: Timer?
    private var rightClickTriggered = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        backgroundColor = UIColor.systemOrange.withAlphaComponent(0.08)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for t in touches {
            activeTouches[t] = t.location(in: self)
        }
        let count = event?.allTouches?.count ?? activeTouches.count
        if count >= 5 {
            twoFingerHoldTimer?.invalidate()
            onFiveFingerExit?()
            return
        }
        if activeTouches.count == 1 {
            touchStartTime = Date()
            totalMovement = 0
            rightClickTriggered = false
        } else if activeTouches.count == 2 {
            totalMovement = 0
            rightClickTriggered = false
            twoFingerHoldTimer?.invalidate()
            twoFingerHoldTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: false) { [weak self] _ in
                guard let self, self.activeTouches.count == 2, self.totalMovement < 12 else { return }
                self.rightClickTriggered = true
                self.onClick?("right")
            }
        } else {
            twoFingerHoldTimer?.invalidate()
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let first = touches.first, let prev = activeTouches[first] else { return }
        let curr = first.location(in: self)
        let dx = curr.x - prev.x
        let dy = curr.y - prev.y
        totalMovement += hypot(dx, dy)

        if totalMovement > 12 {
            twoFingerHoldTimer?.invalidate()
        }

        for t in touches {
            activeTouches[t] = t.location(in: self)
        }

        if activeTouches.count == 1 {
            onMove?(Double(dx) * 1.8, Double(dy) * 1.8)
        } else if activeTouches.count == 2 {
            onScroll?(Double(dx) * 0.5, Double(dy) * 0.5)
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        twoFingerHoldTimer?.invalidate()
        if activeTouches.count == 1, !rightClickTriggered, totalMovement < 8,
           let start = touchStartTime, Date().timeIntervalSince(start) < 0.25 {
            onClick?("left")
        }
        for t in touches { activeTouches.removeValue(forKey: t) }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        twoFingerHoldTimer?.invalidate()
        for t in touches { activeTouches.removeValue(forKey: t) }
    }
}
