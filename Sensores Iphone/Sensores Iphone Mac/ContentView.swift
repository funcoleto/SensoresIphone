//
//  ContentView.swift
//  Sensores Iphone Mac
//
//  Panel principal en macOS para conectar con el iPhone, controlar periféricos,
//  ver la cámara, escuchar/enviar audio y recibir gestos de Trackpad.
//

import SwiftUI
import CoreGraphics
import CoreAudio
import ServiceManagement
import ApplicationServices
import AVFoundation
import ScreenCaptureKit
import CoreBluetooth
import Network
import SensoresCore

// MARK: - Permisos del Mac (pantalla inicial al primer arranque)

enum MacPermissionState: Equatable {
    case notDetermined, granted, denied
    var label: String {
        switch self {
        case .granted: return "Concedido"
        case .notDetermined: return "Por solicitar"
        case .denied: return "Denegado"
        }
    }
}

/// Comprueba y solicita los permisos que el Mac necesita: Accesibilidad
/// (publicar eventos de teclado/ratón), Bluetooth, Red local, Micrófono
/// (capturar audio del sistema) y Grabación de pantalla (ScreenCaptureKit).
@MainActor
final class MacPermissionChecker: NSObject, ObservableObject, CBCentralManagerDelegate {
    @Published private(set) var accessibility: MacPermissionState = .notDetermined
    @Published private(set) var bluetooth: MacPermissionState = .notDetermined
    @Published private(set) var localNetwork: MacPermissionState = .notDetermined
    @Published private(set) var microphone: MacPermissionState = .notDetermined
    @Published private(set) var screenRecording: MacPermissionState = .notDetermined

    private var centralManager: CBCentralManager?
    private var localBrowser: NWBrowser?

    override init() {
        super.init()
        refreshAll()
    }

    /// Sin Accesibilidad no se pueden enviar teclas/clics, y sin Bluetooth
    /// no hay conexión BLE: son los dos imprescindibles.
    var coreGranted: Bool {
        accessibility == .granted && bluetooth == .granted
    }

    func refreshAll() {
        accessibility = AXIsProcessTrusted() ? .granted : .denied
        bluetooth = Self.map(CBManager.authorization)
        microphone = Self.map(AVCaptureDevice.authorizationStatus(for: .audio))
        screenRecording = CGPreflightScreenCaptureAccess() ? .granted : .denied
        // localNetwork no tiene lectura directa: se conserva el último valor.
    }

    private static func map(_ a: CBManagerAuthorization) -> MacPermissionState {
        switch a {
        case .allowedAlways: return .granted
        case .denied, .restricted: return .denied
        case .notDetermined: return .notDetermined
        @unknown default: return .notDetermined
        }
    }

    private static func map(_ s: AVAuthorizationStatus) -> MacPermissionState {
        switch s {
        case .authorized: return .granted
        case .notDetermined: return .notDetermined
        default: return .denied
        }
    }

    func requestAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        refreshAll()
    }

    func requestBluetooth() {
        if centralManager == nil {
            centralManager = CBCentralManager(delegate: self, queue: DispatchQueue.main)
        }
        refreshAll()
    }

    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            bluetooth = Self.map(CBManager.authorization)
        }
    }

    func requestLocalNetwork() {
        localBrowser?.cancel()
        let browser = NWBrowser(for: .bonjour(type: "_sensoresiphone._tcp", domain: nil),
                                using: NWParameters())
        localBrowser = browser
        browser.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch state {
                case .ready:
                    localNetwork = .granted
                    self.localBrowser?.cancel()
                    self.localBrowser = nil
                case .failed:
                    localNetwork = .denied
                    self.localBrowser = nil
                default:
                    break
                }
            }
        }
        browser.start(queue: .main)
    }

    func requestMicrophone() {
        AVCaptureDevice.requestAccess(for: .audio) { _ in
            Task { @MainActor [weak self] in self?.refreshAll() }
        }
    }

    func requestScreenRecording() {
        _ = CGRequestScreenCaptureAccess()
        refreshAll()
    }

    func requestAll() {
        requestAccessibility()
        requestBluetooth()
        requestLocalNetwork()
        requestMicrophone()
        requestScreenRecording()
    }

    /// Abre el panel concreto de Ajustes del Sistema para un permiso.
    func openSettings(for pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }
}

private struct MacPermissionsOnboardingView: View {
    @ObservedObject var checker: MacPermissionChecker
    let onComplete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Bienvenido a Sensores iPhone Mac")
                .font(.title2.bold())
            Text("Antes de empezar, concede los permisos que la app necesita en este Mac. Sin Accesibilidad no podrá enviar teclas ni clics; sin Bluetooth no podrá conectar por BLE con el iPhone. El resto se puede conceder ahora o después desde Configuración.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            permissionRow(icon: "hand.point.up.left", title: "Accesibilidad",
                          detail: "Enviar eventos de teclado y ratón al Mac.",
                          state: checker.accessibility, pane: "Privacy_Accessibility") { checker.requestAccessibility() }
            permissionRow(icon: "antenna.radiowaves.left.and.right", title: "Bluetooth",
                          detail: "Conectar con el teléfono seleccionado (Configuración ⚙️).",
                          state: checker.bluetooth, pane: "Privacy_Bluetooth") { checker.requestBluetooth() }
            permissionRow(icon: "network", title: "Red local",
                          detail: "Buscar y conectar con el iPhone por WiFi/USB (Bonjour).",
                          state: checker.localNetwork, pane: "Privacy_LocalNetwork") { checker.requestLocalNetwork() }
            permissionRow(icon: "mic", title: "Micrófono",
                          detail: "Capturar el audio del sistema para el altavoz del iPhone.",
                          state: checker.microphone, pane: "Privacy_Microphone") { checker.requestMicrophone() }
            permissionRow(icon: "video", title: "Grabación de pantalla",
                          detail: "Capturar el audio del sistema con ScreenCaptureKit.",
                          state: checker.screenRecording, pane: "Privacy_ScreenCapture") { checker.requestScreenRecording() }

            HStack(spacing: 10) {
                Button("Solicitar permisos") { checker.requestAll() }
                Spacer()
                Button("Continuar") { onComplete() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!checker.coreGranted)
            }
            Text(checker.coreGranted
                ? "Accesibilidad y Bluetooth concedidos. Puedes revisar el resto desde Configuración."
                : "Faltan Accesibilidad y/o Bluetooth: sin ellos el teclado, el ratón y la conexión BLE no funcionarán.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(24)
        .frame(width: 560)
        .onAppear { checker.refreshAll() }
    }

    @ViewBuilder
    private func permissionRow(icon: String, title: String, detail: String,
                               state: MacPermissionState, pane: String,
                               request: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).frame(width: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text(state.label)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(stateColor(state).opacity(0.15))
                .foregroundStyle(stateColor(state))
                .clipShape(Capsule())
            if state == .granted {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            } else if state == .denied {
                Button("Ajustes") { checker.openSettings(for: pane) }
                    .controlSize(.small)
            } else {
                Button("Permitir", action: request)
                    .controlSize(.small)
            }
        }
        .padding(10)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private func stateColor(_ state: MacPermissionState) -> Color {
        switch state {
        case .granted: return .green
        case .denied: return .red
        case .notDetermined: return .orange
        }
    }
}

@MainActor
final class MacAudioService: NSObject, ObservableObject, SCStreamOutput {
    private var engine: AVAudioEngine?
    private var playerNode: AVAudioPlayerNode?
    private let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!

    private var scStream: SCStream?
    private let audioQueue = DispatchQueue(label: "com.sensoresiphone.macaudio")
    private var shmPtr: UnsafeMutableRawPointer?

    var isMonitorEnabled = true
    var micVolume: Float = 1.0 {
        didSet { playerNode?.volume = micVolume }
    }
    nonisolated(unsafe) var speakerGain: Float = 1.0
    var onMacAudioData: ((Data) -> Void)?
    private var isSendingToPhone = false

    private func writeToSharedMic(_ data: Data) {
        if shmPtr == nil {
            let fd = open("/tmp/sensores_mic_audio", O_CREAT | O_RDWR, 0o666)
            if fd >= 0 {
                let totalSize = 8 + 32768 * MemoryLayout<Float>.size
                ftruncate(fd, off_t(totalSize))
                fchmod(fd, 0o666)
                let ptr = mmap(nil, totalSize, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0)
                if ptr != MAP_FAILED {
                    shmPtr = ptr
                }
                close(fd)
            }
        }
        guard let base = shmPtr else { return }
        let writeIdxPtr = base.assumingMemoryBound(to: UInt32.self)
        let samplesPtr = base.advanced(by: 8).assumingMemoryBound(to: Float.self)
        data.withUnsafeBytes { raw in
            let floats = raw.bindMemory(to: Float.self)
            for sample in floats {
                let idx = writeIdxPtr.pointee
                samplesPtr[Int(idx % 32768)] = sample
                writeIdxPtr.pointee = idx &+ 1
            }
        }
    }

    func playIncomingMic(_ data: Data) {
        writeToSharedMic(data)
        guard isMonitorEnabled else { return }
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
    }

    func setSendingToPhone(_ active: Bool) {
        isSendingToPhone = active
        if active {
            Task {
                await startSystemAudioCapture()
            }
        } else {
            Task {
                try? await scStream?.stopCapture()
                scStream = nil
            }
        }
    }

    private func startSystemAudioCapture() async {
        guard scStream == nil else { return }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            guard let display = content.displays.first else { return }
            let filter = SCContentFilter(display: display, excludingWindows: [])
            let config = SCStreamConfiguration()
            config.capturesAudio = true
            config.excludesCurrentProcessAudio = true
            config.sampleRate = 16000
            config.channelCount = 1
            config.width = 2
            config.height = 2

            let stream = SCStream(filter: filter, configuration: config, delegate: nil)
            try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: audioQueue)
            try await stream.startCapture()
            self.scStream = stream
        } catch {
            print("Error capturando audio del sistema: \(error.localizedDescription)")
        }
    }

    nonisolated func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio else { return }
        var blockBuffer: CMBlockBuffer?
        var audioBufferList = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 1, mDataByteSize: 0, mData: nil))
        let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: nil,
            bufferListOut: &audioBufferList,
            bufferListSize: MemoryLayout<AudioBufferList>.size,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: 0,
            blockBufferOut: &blockBuffer
        )
        guard status == noErr, let mData = audioBufferList.mBuffers.mData else { return }
        let byteCount = Int(audioBufferList.mBuffers.mDataByteSize)
        guard byteCount > 0 else { return }

        let gain = speakerGain
        var floats = [Float](repeating: 0, count: byteCount / MemoryLayout<Float>.size)
        mData.assumingMemoryBound(to: Float.self).withMemoryRebound(to: Float.self, capacity: floats.count) { ptr in
            for i in 0..<floats.count {
                floats[i] = ptr[i] * gain
            }
        }
        let data = floats.withUnsafeBufferPointer { Data(buffer: $0) }
        Task { @MainActor [weak self] in
            self?.onMacAudioData?(data)
        }
    }

    private func ensureEngine() {
        if engine == nil {
            let eng = AVAudioEngine()
            let player = AVAudioPlayerNode()
            eng.attach(player)
            eng.connect(player, to: eng.mainMixerNode, format: format)
            self.engine = eng
            self.playerNode = player
        }
        if let engine, !engine.isRunning {
            try? engine.start()
        }
        playerNode?.play()
    }
}

struct ContentView: View {
    @StateObject private var client = MacClientTransport()
    @StateObject private var audioService = MacAudioService()

    @State private var isMicActive = false
    @AppStorage("isMonitorMic") private var isMonitorMic = true
    @State private var isDriverInstalled = FileManager.default.fileExists(atPath: "/Library/Audio/Plug-Ins/HAL/SensoresMic.driver")
    @State private var driverProgress: Double? = nil
    @State private var driverStatusMessage = ""
    @State private var isSpeakerActive = false
    @State private var isMacMuted = false
    @State private var isCameraActive = false
    @AppStorage("isFrontCamera") private var isFrontCamera = false
    @State private var isCameraExpanded = false
    @State private var isTrackpadActive = false
    @AppStorage("isSensorsEnabled") private var isSensorsEnabled = true
    @AppStorage("micVolume") private var micVolume: Double = 1.0
    @AppStorage("speakerVolume") private var speakerVolume: Double = 1.0
    @AppStorage("mouseSpeed") private var mouseSpeed: Double = 1.8
    @AppStorage("manualIP") private var manualIP: String = ""
    @AppStorage("autoConnectEnabled") private var autoConnectEnabled = true
    @AppStorage("connectionMode") private var connectionModeRaw = WireConnectionMode.automatic.rawValue
    @State private var launchAtLogin = (SMAppService.mainApp.status == .enabled)
    @State private var showInfo = false

    @State private var cameraImage: NSImage?
    @State private var availableLenses: [CameraLensInfo] = []
    @State private var cameraZoom: Double = 1.0
    @State private var capturedPhotos: [(id: UUID, date: Date, image: NSImage)] = []
    @State private var latestSamples: [String: SensorValue] = [:]
    /// Modificadores que el iPhone mantiene pulsados en el Mac (vía .modifierPress).
    @State private var heldModifiers: Set<String> = []
    @State private var showSettings = false
    /// Pantalla inicial de permisos del Mac: solo la primera vez.
    @AppStorage("macPermissionsCompleted") private var macPermissionsCompleted = false
    @State private var showPermissions = !UserDefaults.standard.bool(forKey: "macPermissionsCompleted")
    @StateObject private var permissionChecker = MacPermissionChecker()
    @State private var servicesStarted = false

    var body: some View {
        VStack(spacing: 16) {
            // Cabecera y estado de conexión
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Sensores iPhone Mac")
                            .font(.title2.bold())
                        HStack(spacing: 6) {
                            Circle()
                                .fill(client.isConnected ? Color.green : Color.orange)
                                .frame(width: 8, height: 8)
                            Text(client.statusText)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Toggle("Intentar conectar siempre (WiFi/USB/Bluetooth)", isOn: $autoConnectEnabled)
                                .toggleStyle(.checkbox)
                                .font(.caption)
                                .onChange(of: autoConnectEnabled) { enabled in
                                    client.setAutoConnect(enabled)
                                }
                            if !client.candidateLatencies.isEmpty {
                                Text(client.candidateLatencies
                                    .sorted { $0.key.rawValue < $1.key.rawValue }
                                    .map { "\($0.key.displayName): \(Int($0.value.rounded())) ms" }
                                    .joined(separator: " · "))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    Spacer()

                    Toggle("Iniciar al arrancar Mac", isOn: $launchAtLogin)
                        .toggleStyle(.checkbox)
                        .font(.caption)
                        .onChange(of: launchAtLogin) { enabled in
                            do {
                                if enabled {
                                    try SMAppService.mainApp.register()
                                } else {
                                    try SMAppService.mainApp.unregister()
                                }
                            } catch {
                                print("Error configurando inicio automático: \(error.localizedDescription)")
                            }
                        }

                    Button {
                        showSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                            .font(.title3)
                    }
                    .buttonStyle(.borderless)
                    .help("Configuración (Bluetooth y conexión)")

                    Button {
                        showInfo = true
                    } label: {
                        Image(systemName: "info.circle")
                            .font(.title3)
                    }
                    .buttonStyle(.borderless)
                    .help("Cómo funciona")

                    Button(client.isConnected ? "Desconectar" : "Buscar y Conectar") {
                        if client.isConnected {
                            autoConnectEnabled = false
                            client.stop()
                        } else {
                            autoConnectEnabled = true
                            client.setConnectionMode(WireConnectionMode(rawValue: connectionModeRaw) ?? .automatic)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                }

                Divider()

                // Modo de conexión: automático (menor latencia) o forzado a un transporte
                Picker("Conexión", selection: $connectionModeRaw) {
                    ForEach(WireConnectionMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode.rawValue)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .onChange(of: connectionModeRaw) { raw in
                    client.setConnectionMode(WireConnectionMode(rawValue: raw) ?? .automatic,
                                             startImmediately: autoConnectEnabled)
                }
                .help("Automático: usa WiFi, USB o Bluetooth, el de menor latencia. Solo …: fuerza ese transporte.")

                // Fila de conexión manual / USB y estado del driver
                HStack(spacing: 12) {
                    TextField("IP del iPhone", text: $manualIP)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 140)
                    Button("Conectar IP") {
                        autoConnectEnabled = true
                        connectionModeRaw = WireConnectionMode.wifi.rawValue
                        client.setConnectionMode(.wifi)
                        client.connectManual(host: manualIP)
                    }
                    .disabled(manualIP.trimmingCharacters(in: .whitespaces).isEmpty)
                    Button("USB") {
                        autoConnectEnabled = true
                        connectionModeRaw = WireConnectionMode.usb.rawValue
                        client.setConnectionMode(.usb)
                    }
                    .help("Conectar por cable USB (requiere Compartir Internet por USB activo en el iPhone)")

                    Spacer()

                    Image(systemName: isDriverInstalled ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(isDriverInstalled ? .green : .orange)
                    Text(isDriverInstalled ? "Driver instalado" : "Driver no instalado")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button(isDriverInstalled ? "Reinstalar Driver" : "Instalar Driver") {
                        installMicDriver(force: true)
                    }
                    .controlSize(.small)
                    if isDriverInstalled {
                        Button("Desinstalar Driver") {
                            uninstallMicDriver()
                        }
                        .controlSize(.small)
                        .disabled(driverProgress != nil)
                    }
                }

                if let progress = driverProgress {
                    HStack(spacing: 10) {
                        ProgressView(value: progress, total: 1.0)
                        Text("\(Int(progress * 100))%")
                            .font(.caption.monospacedDigit())
                            .frame(width: 38, alignment: .trailing)
                        if !driverStatusMessage.isEmpty {
                            Text(driverStatusMessage)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                // Sliders en 2 columnas para que sean cómodos y anchos
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 20), GridItem(.flexible(), spacing: 20)], spacing: 10) {
                    HStack(spacing: 8) {
                        Image(systemName: "mic")
                            .frame(width: 18)
                        Text("Mic")
                            .frame(width: 34, alignment: .leading)
                        Slider(value: $micVolume, in: 0...2)
                            .onChange(of: micVolume) { v in audioService.micVolume = Float(v) }
                        Text(String(format: "%.0f%%", micVolume * 100))
                            .font(.caption.monospacedDigit())
                            .frame(width: 40, alignment: .trailing)
                    }
                    HStack(spacing: 8) {
                        Image(systemName: "speaker.wave.2")
                            .frame(width: 18)
                        Text("Alt.")
                            .frame(width: 34, alignment: .leading)
                        Slider(value: $speakerVolume, in: 0...2)
                            .onChange(of: speakerVolume) { v in audioService.speakerGain = Float(v) }
                        Text(String(format: "%.0f%%", speakerVolume * 100))
                            .font(.caption.monospacedDigit())
                            .frame(width: 40, alignment: .trailing)
                    }
                    HStack(spacing: 8) {
                        Image(systemName: "cursorarrow.motionlines")
                            .frame(width: 18)
                        Text("Ratón")
                            .frame(width: 34, alignment: .leading)
                        Slider(value: $mouseSpeed, in: 0.5...12.0)
                        Text(String(format: "%.1fx", mouseSpeed))
                            .font(.caption.monospacedDigit())
                            .frame(width: 40, alignment: .trailing)
                    }
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .frame(width: 18)
                        Text("Zoom")
                            .frame(width: 34, alignment: .leading)
                        Slider(value: $cameraZoom, in: 1.0...10.0)
                            .onChange(of: cameraZoom) { z in client.send(.setZoom(z)) }
                        Text(String(format: "%.1fx", cameraZoom))
                            .font(.caption.monospacedDigit())
                            .frame(width: 40, alignment: .trailing)
                    }
                }
                .font(.caption)
            }
            .padding()
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 12))

            // Controles de periféricos del iPhone
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Periféricos del iPhone")
                        .font(.headline)
                    Spacer()
                    if !availableLenses.isEmpty {
                        Menu("Lentes") {
                            ForEach(availableLenses, id: \.id) { lens in
                                Button(lens.name) {
                                    client.send(.selectLens(id: lens.id))
                                }
                            }
                        }
                        .font(.caption)
                    }
                    Button(isFrontCamera ? "Cámara: Frontal" : "Cámara: Trasera") {
                        isFrontCamera.toggle()
                        client.send(.cameraPosition(front: isFrontCamera))
                    }
                    .font(.caption)
                    Toggle("Silenciar Mac", isOn: $isMacMuted)
                        .toggleStyle(.switch)
                        .font(.caption)
                        .onChange(of: isMacMuted) { muted in
                            setMacSystemMuted(muted)
                        }
                    Toggle("Escuchar micrófono", isOn: $isMonitorMic)
                        .toggleStyle(.switch)
                        .font(.caption)
                        .onChange(of: isMonitorMic) { newValue in
                            audioService.isMonitorEnabled = newValue
                        }
                }

                HStack(spacing: 12) {
                    MacPeripheralToggle(
                        title: "Micrófono",
                        subtitle: isMicActive ? (isMonitorMic ? "Escuchando" : "Silenciado") : "Desactivado",
                        systemImage: isMicActive ? "mic.fill" : "mic",
                        isActive: $isMicActive,
                        tint: .red
                    ) {
                        client.send(.peripheralState(peripheral: "mic", active: isMicActive))
                    }

                    MacPeripheralToggle(
                        title: "Altavoz",
                        subtitle: isSpeakerActive ? "Enviando audio" : "Desactivado",
                        systemImage: isSpeakerActive ? "speaker.wave.3.fill" : "speaker.wave.2",
                        isActive: $isSpeakerActive,
                        tint: .blue
                    ) {
                        audioService.setSendingToPhone(isSpeakerActive)
                        client.send(.peripheralState(peripheral: "speaker", active: isSpeakerActive))
                    }

                    MacPeripheralToggle(
                        title: "Cámara",
                        subtitle: isCameraActive ? "Video activo" : "Desactivada",
                        systemImage: isCameraActive ? "camera.fill" : "camera",
                        isActive: $isCameraActive,
                        tint: .purple
                    ) {
                        if !isCameraActive { cameraImage = nil }
                        client.send(.peripheralState(peripheral: "camera", active: isCameraActive))
                    }

                    MacPeripheralToggle(
                        title: "Trackpad",
                        subtitle: isTrackpadActive ? "Controlando ratón" : "Desactivado",
                        systemImage: isTrackpadActive ? "hand.tap.fill" : "hand.tap",
                        isActive: $isTrackpadActive,
                        tint: .orange
                    ) {
                        client.send(.peripheralState(peripheral: "trackpad", active: isTrackpadActive))
                    }
                }
                // Sliders de volumen y velocidad del ratón
                HStack(spacing: 20) {
                    HStack(spacing: 6) {
                        Image(systemName: "mic")
                        Slider(value: $micVolume, in: 0...2)
                            .onChange(of: micVolume) { v in audioService.micVolume = Float(v) }
                    }
                    HStack(spacing: 6) {
                        Image(systemName: "speaker.wave.2")
                        Slider(value: $speakerVolume, in: 0...2)
                            .onChange(of: speakerVolume) { v in audioService.speakerGain = Float(v) }
                    }
                    HStack(spacing: 6) {
                        Image(systemName: "cursorarrow.motionlines")
                        Slider(value: $mouseSpeed, in: 0.5...12.0)
                        Text(String(format: "%.1fx", mouseSpeed))
                            .font(.caption.monospacedDigit())
                            .frame(width: 38)
                    }
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                        Slider(value: $cameraZoom, in: 1.0...10.0)
                            .onChange(of: cameraZoom) { z in client.send(.setZoom(z)) }
                        Text(String(format: "%.1fx", cameraZoom))
                            .font(.caption.monospacedDigit())
                            .frame(width: 34)
                    }
                }
                .font(.caption)
            }
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 12))

            // Vista previa de cámara / estado de sensores
            HStack(spacing: 16) {
                // Área de cámara en directo
                ZStack(alignment: .topTrailing) {
                    if let img = cameraImage, isCameraActive, !isCameraExpanded {
                        Image(nsImage: img)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        VStack(spacing: 8) {
                            Image(systemName: isCameraActive ? "video.fill" : "video.slash")
                                .font(.largeTitle)
                                .foregroundStyle(isCameraActive ? .purple : .secondary)
                            Text(isCameraExpanded ? "Cámara en ventana ampliada" : (isCameraActive ? "Esperando vídeo del iPhone..." : "Cámara desactivada"))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }

                    if isCameraActive {
                        HStack(spacing: 6) {
                            if cameraImage != nil {
                                Button {
                                    capturePhotoToList()
                                } label: {
                                    Image(systemName: "camera.circle.fill")
                                        .padding(6)
                                }
                                .buttonStyle(.bordered)
                                .help("Capturar foto en la lista")
                            }
                            Button {
                                openCameraWindow()
                            } label: {
                                Image(systemName: "arrow.up.left.and.arrow.down.right")
                                    .padding(6)
                            }
                            .buttonStyle(.bordered)
                            .help("Ampliar cámara en nueva ventana")
                        }
                        .padding(8)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .windowBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(Color.secondary.opacity(0.2), lineWidth: 1)
                )

                // Lista de capturas guardadas al lado de la cámara
                if !capturedPhotos.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Capturas (\(capturedPhotos.count))")
                            .font(.headline)
                        ScrollView {
                            VStack(spacing: 8) {
                                ForEach(capturedPhotos, id: \.id) { item in
                                    HStack(spacing: 8) {
                                        Image(nsImage: item.image)
                                            .resizable()
                                            .scaledToFill()
                                            .frame(width: 48, height: 36)
                                            .clipShape(RoundedRectangle(cornerRadius: 6))
                                            .onTapGesture {
                                                openPhotoPreview(item.image)
                                            }
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(item.date, style: .time)
                                                .font(.caption.monospacedDigit())
                                            Button("Exportar") {
                                                exportPhoto(item.image)
                                            }
                                            .buttonStyle(.link)
                                            .font(.caption2)
                                        }
                                        Spacer()
                                    }
                                    .padding(6)
                                    .background(Color(nsColor: .controlBackgroundColor))
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                                }
                            }
                        }
                    }
                    .padding()
                    .frame(width: 190, alignment: .leading)
                    .background(Color(nsColor: .windowBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10)
                            .stroke(Color.secondary.opacity(0.2), lineWidth: 1)
                    )
                }

                // Resumen de sensores en tiempo real (se oculta al ampliar cámara)
                if !isCameraExpanded {
                    VStack(alignment: .leading, spacing: 10) {
                        Toggle("Sensores", isOn: $isSensorsEnabled)
                            .font(.headline)
                        if isSensorsEnabled {
                            SensorStatusRow(name: "Aceleración (userAcceleration)", value: formatSensor("userAcceleration"))
                            SensorStatusRow(name: "Gravedad (gravity)", value: formatSensor("gravity"))
                            SensorStatusRow(name: "Actitud (motion)", value: formatSensor("motion"))
                        } else {
                            Text("Sensores pausados")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .padding()
                    .frame(width: 280, alignment: .leading)
                    .background(Color(nsColor: .windowBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10)
                            .stroke(Color.secondary.opacity(0.2), lineWidth: 1)
                    )
                }
            }
        }
        .padding(20)
        .frame(minWidth: 740, minHeight: 480)
        .sheet(isPresented: $showPermissions) {
            MacPermissionsOnboardingView(checker: permissionChecker) {
                macPermissionsCompleted = true
                showPermissions = false
                startServices()
            }
        }
        .sheet(isPresented: $showSettings) {
            MacSettingsView(client: client,
                            connectionModeRaw: $connectionModeRaw,
                            autoConnectEnabled: $autoConnectEnabled,
                            showPermissions: $showPermissions)
        }
        .sheet(isPresented: $showInfo) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Cómo funciona Sensores iPhone Mac")
                    .font(.title3.bold())
                Divider()
                Text("• **Conexión**: Ambos dispositivos deben estar en la misma red WiFi.")
                Text("• **Trackpad**: Actívalo en iOS o Mac. 1 dedo mueve el cursor, toque con 1 dedo = clic izquierdo, toque con 2 dedos = clic derecho, 2 dedos arriba/abajo = rueda del ratón, 5 dedos salir. Requiere permiso de Accesibilidad en Ajustes del Sistema.")
                Text("• **Cámara**: Muestra vídeo en directo desde la cámara trasera del iPhone.")
                Text("• **Micrófono**: Escucha el micrófono del iPhone en el Mac (puedes silenciar la escucha local arriba). Para que otras apps del Mac lo usen como entrada de sistema se requiere un driver de audio virtual (p. ej. BlackHole).")
                Text("• **Altavoz**: Envía audio desde el Mac para reproducirlo en el altavoz del iPhone.")
                Spacer()
                HStack {
                    Spacer()
                    Button("Cerrar") { showInfo = false }
                        .buttonStyle(.borderedProminent)
                }
            }
            .padding(20)
            .frame(width: 480, height: 340)
        }
        .onAppear {
            // Sin pasar la pantalla inicial de permisos no se arranca nada.
            if macPermissionsCompleted { startServices() }
        }
    }

    private func startServices() {
        guard !servicesStarted else { return }
        servicesStarted = true
            installMicDriverIfNeeded()
            audioService.onMacAudioData = { data in
                client.send(.audioData(data))
            }
            client.onMessage = { msg in
                handle(msg)
            }
            client.setConnectionMode(WireConnectionMode(rawValue: connectionModeRaw) ?? .automatic,
                                     startImmediately: autoConnectEnabled)
    }

    private func handle(_ msg: WireMessage) {
        switch msg {
        case .sensorSample(let sample):
            latestSamples[sample.sensorId] = sample.value
        case .peripheralState(let peripheral, let active):
            switch peripheral {
            case "mic": isMicActive = active
            case "speaker":
                isSpeakerActive = active
                audioService.setSendingToPhone(active)
            case "camera":
                isCameraActive = active
                if !active { cameraImage = nil }
            case "trackpad": isTrackpadActive = active
            default: break
            }
        case .cameraFrame(let data):
            if isCameraActive, let img = NSImage(data: data) {
                cameraImage = img
            }
        case .audioData(let data):
            if isMicActive {
                audioService.playIncomingMic(data)
            }
        case .mouseMove(let dx, let dy):
            moveMouse(dx: dx * mouseSpeed / 1.8, dy: dy * mouseSpeed / 1.8)
        case .cameraPosition(let front):
            isFrontCamera = front
        case .cameraLenses(let lenses):
            availableLenses = lenses
        case .capturedPhoto(let data):
            if let img = NSImage(data: data) {
                capturedPhotos.insert((UUID(), Date(), img), at: 0)
            }
        case .selectLens, .setZoom, .ping, .pong:
            break
        case .mouseClick(let button):
            clickMouse(right: button == "right")
        case .mouseScroll(let dx, let dy):
            scrollMouse(dx: dx, dy: dy)
        case .keyPress(let keyCode, let modifiers):
            sendKey(keyCode: keyCode, modifiers: modifiers)
        case .modifierPress(let modifier, let pressed):
            postModifier(modifier, pressed: pressed)
        }
    }

    private func moveMouse(dx: Double, dy: Double) {
        guard let current = CGEvent(source: nil)?.location else { return }
        let next = CGPoint(x: current.x + dx, y: current.y + dy)
        let move = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: next, mouseButton: .left)
        move?.post(tap: .cghidEventTap)
    }

    private func clickMouse(right: Bool) {
        guard let current = CGEvent(source: nil)?.location else { return }
        let downType: CGEventType = right ? .rightMouseDown : .leftMouseDown
        let upType: CGEventType = right ? .rightMouseUp : .leftMouseUp
        let btn: CGMouseButton = right ? .right : .left
        CGEvent(mouseEventSource: nil, mouseType: downType, mouseCursorPosition: current, mouseButton: btn)?.post(tap: .cghidEventTap)
        CGEvent(mouseEventSource: nil, mouseType: upType, mouseCursorPosition: current, mouseButton: btn)?.post(tap: .cghidEventTap)
    }

    private func scrollMouse(dx: Double, dy: Double) {
        let scroll = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: Int32(dy * 12), wheel2: Int32(dx * 12), wheel3: 0)
        scroll?.post(tap: .cghidEventTap)
    }

    /// Reproduce la pulsación REAL de un modificador (evento flagsChanged con
    /// su virtual key, como el teclado físico). Poner solo el flag en otra
    /// tecla no dispara gestos del sistema como el dictado por doble Control.
    private func postModifier(_ modifier: String, pressed: Bool) {
        let code: CGKeyCode
        switch modifier {
        case "ctrl": code = 59        // Control izquierdo
        case "shift": code = 56       // Shift izquierdo
        case "alt": code = 58         // Option izquierdo
        case "altgr": code = 61       // Option derecho
        case "cmd": code = 55         // Command izquierdo
        case "fn": code = 63          // Fn
        default: return
        }
        if pressed { heldModifiers.insert(modifier) } else { heldModifiers.remove(modifier) }
        guard let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: pressed) else { return }
        event.type = .flagsChanged
        event.flags = modifierFlags(for: heldModifiers)
        event.post(tap: .cghidEventTap)
    }

    private func modifierFlags(for modifiers: Set<String>) -> CGEventFlags {
        var flags: CGEventFlags = []
        if modifiers.contains("ctrl") { flags.insert(.maskControl) }
        if modifiers.contains("shift") { flags.insert(.maskShift) }
        if modifiers.contains("alt") || modifiers.contains("altgr") { flags.insert(.maskAlternate) }
        if modifiers.contains("cmd") { flags.insert(.maskCommand) }
        if modifiers.contains("fn") { flags.insert(.maskSecondaryFn) }
        return flags
    }

    private func sendKey(keyCode: UInt16, modifiers: [String]) {
        if modifiers.contains("fn") {
            let mediaKey: Int32? = switch keyCode {
            case 122: 3 // F1 -> Brillo -
            case 120: 2 // F2 -> Brillo +
            case 109: 7 // F10 -> Silencio
            case 103: 1 // F11 -> Volumen -
            case 111: 0 // F12 -> Volumen +
            default: nil
            }
            if let key = mediaKey {
                postMediaKey(key)
                return
            }
        }

        var flags = modifierFlags(for: Set(modifiers))
        flags.formUnion(modifierFlags(for: heldModifiers))

        let down = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(keyCode), keyDown: true)
        down?.flags = flags
        down?.post(tap: .cghidEventTap)

        let up = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(keyCode), keyDown: false)
        up?.flags = flags
        up?.post(tap: .cghidEventTap)
    }

    private func postMediaKey(_ key: Int32) {
        func send(down: Bool) {
            let flags = NSEvent.ModifierFlags(rawValue: down ? 0xa00 : 0xb00)
            let data1 = Int((key << 16) | (down ? 0xa00 : 0xb00))
            let ev = NSEvent.otherEvent(
                with: .systemDefined,
                location: .zero,
                modifierFlags: flags,
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                subtype: 8,
                data1: data1,
                data2: -1
            )
            ev?.cgEvent?.post(tap: .cghidEventTap)
        }
        send(down: true)
        send(down: false)
    }

    private func installMicDriverIfNeeded() {
        let driverBinary = "/Library/Audio/Plug-Ins/HAL/SensoresMic.driver/Contents/MacOS/SensoresMicDriver"
        let sourcePath = "/Users/brus/Documents/git/SensoresIphone/Sensores Iphone/SensoresMicDriver/SensoresMicDriver.c"
        let scriptPath = "/Users/brus/Documents/git/SensoresIphone/Sensores Iphone/SensoresMicDriver/install_driver.sh"
        guard FileManager.default.fileExists(atPath: scriptPath) else { return }

        let fm = FileManager.default
        let needsInstall: Bool
        if !fm.fileExists(atPath: driverBinary) {
            needsInstall = true
        } else if let srcDate = (try? fm.attributesOfItem(atPath: sourcePath))?[.modificationDate] as? Date,
                  let drvDate = (try? fm.attributesOfItem(atPath: driverBinary))?[.modificationDate] as? Date {
            needsInstall = srcDate > drvDate
        } else {
            needsInstall = false
        }
        guard needsInstall else { return }
        installMicDriver(force: true)
    }

    private func installMicDriver(force: Bool) {
        let scriptPath = "/Users/brus/Documents/git/SensoresIphone/Sensores Iphone/SensoresMicDriver/install_driver.sh"
        guard FileManager.default.fileExists(atPath: scriptPath) else { return }
        driverProgress = 0.15
        driverStatusMessage = "Solicitando permisos..."
        DispatchQueue.global(qos: .userInitiated).async {
            DispatchQueue.main.async {
                driverProgress = 0.40
                driverStatusMessage = "Compilando e instalando driver..."
            }
            let source = "do shell script \"cd /tmp && bash '\(scriptPath)'\" with administrator privileges"
            var error: NSDictionary?
            NSAppleScript(source: source)?.executeAndReturnError(&error)
            DispatchQueue.main.async {
                driverProgress = 0.90
                driverStatusMessage = "Verificando..."
                isDriverInstalled = FileManager.default.fileExists(atPath: "/Library/Audio/Plug-Ins/HAL/SensoresMic.driver")
                driverProgress = 1.0
                driverStatusMessage = error == nil ? "Instalación completada" : "Cancelado o con error"
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    driverProgress = nil
                    driverStatusMessage = ""
                }
            }
        }
    }

    private func uninstallMicDriver() {
        driverProgress = 0.25
        driverStatusMessage = "Desinstalando driver..."
        DispatchQueue.global(qos: .userInitiated).async {
            let source = "do shell script \"rm -rf /Library/Audio/Plug-Ins/HAL/SensoresMic.driver && killall -9 coreaudiod || true\" with administrator privileges"
            var error: NSDictionary?
            NSAppleScript(source: source)?.executeAndReturnError(&error)
            DispatchQueue.main.async {
                isDriverInstalled = FileManager.default.fileExists(atPath: "/Library/Audio/Plug-Ins/HAL/SensoresMic.driver")
                driverProgress = 1.0
                driverStatusMessage = error == nil ? "Desinstalado" : "Cancelado o con error"
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    driverProgress = nil
                    driverStatusMessage = ""
                }
            }
        }
    }

    private func setMacSystemMuted(_ muted: Bool) {
        var deviceID = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceID) == noErr else { return }

        var muteVal: UInt32 = muted ? 1 : 0
        var muteAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectSetPropertyData(deviceID, &muteAddress, 0, nil, UInt32(MemoryLayout<UInt32>.size), &muteVal)
    }

    private func capturePhotoToList() {
        guard let img = cameraImage else { return }
        capturedPhotos.insert((UUID(), Date(), img), at: 0)
    }

    private func openPhotoPreview(_ img: NSImage) {
        let view = CameraWindowView(image: .constant(img), isFront: $isFrontCamera)
        let hosting = NSHostingController(rootView: view)
        let win = NSWindow(contentViewController: hosting)
        win.title = "Captura"
        win.styleMask = [.titled, .closable, .resizable, .miniaturizable]
        win.setContentSize(NSSize(width: 800, height: 600))
        win.makeKeyAndOrderFront(nil)
    }

    private func exportPhoto(_ img: NSImage) {
        guard let tiff = img.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "Captura-iPhone.png"
        if panel.runModal() == .OK, let url = panel.url {
            try? png.write(to: url)
        }
    }

    private func openCameraWindow() {
        isCameraExpanded = true
        let view = CameraWindowView(image: $cameraImage, isFront: $isFrontCamera)
        let hosting = NSHostingController(rootView: view)
        let win = NSWindow(contentViewController: hosting)
        win.title = isFrontCamera ? "Cámara Frontal" : "Cámara Trasera"
        win.styleMask = [.titled, .closable, .resizable, .miniaturizable]
        win.setContentSize(NSSize(width: 800, height: 600))
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: win, queue: .main) { _ in
            Task { @MainActor in
                isCameraExpanded = false
            }
        }
        win.makeKeyAndOrderFront(nil)
    }

    private func formatSensor(_ id: String) -> String {
        guard let val = latestSamples[id] else { return "Sin datos" }
        switch val {
        case .userAcceleration(let x, let y, let z),
             .gravity(let x, let y, let z),
             .acceleration(let x, let y, let z),
             .rotation(let x, let y, let z),
             .magneticField(let x, let y, let z):
            return String(format: "%+.2f, %+.2f, %+.2f", x, y, z)
        case .attitude(let p, let r, let y):
            return String(format: "p:%+.2f r:%+.2f y:%+.2f", p, r, y)
        default:
            return "Activo"
        }
    }
}

/// Ventana de configuración del Mac: activar/desactivar el Bluetooth, elegir
/// el teléfono concreto (se recuerda en este Mac) y el modo de conexión.
private struct MacSettingsView: View {
    @ObservedObject var client: MacClientTransport
    @Binding var connectionModeRaw: String
    @Binding var autoConnectEnabled: Bool
    @Binding var showPermissions: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Configuración").font(.title3.bold())
                Spacer()
                Button("Cerrar") { dismiss() }
            }

            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle("Bluetooth activado", isOn: Binding(
                        get: { client.bleEnabled },
                        set: { client.setBluetoothEnabled($0) }
                    ))
                    Text(client.bluetoothStateText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("El iPhone debe tener la app abierta y el permiso de Bluetooth concedido (pantalla inicial de permisos en iOS).")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    HStack {
                        Text("Teléfonos detectados").font(.headline)
                        Spacer()
                        Button("Buscar de nuevo") {
                            // Buscar/conectar por BLE exige que el modo lo
                            // permita: si estaba en Solo WiFi/USB, pasar a Automático.
                            if connectionModeRaw == WireConnectionMode.wifi.rawValue
                                || connectionModeRaw == WireConnectionMode.usb.rawValue {
                                connectionModeRaw = WireConnectionMode.automatic.rawValue
                            }
                            client.rescanBluetooth()
                        }
                        .controlSize(.small)
                    }
                    if client.discoveredBleDevices.isEmpty {
                        Text("Ningún teléfono todavía: mantén la app del iPhone abierta cerca del Mac y pulsa «Buscar de nuevo».")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(client.discoveredBleDevices) { device in
                            HStack(spacing: 10) {
                                Image(systemName: "iphone")
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(device.name).font(.subheadline.weight(.medium))
                                    Text("\(client.selectedBleDeviceID == device.id ? "Seleccionado · " : "")Señal \(device.rssi) dBm")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if client.selectedBleDeviceID == device.id && client.activeTransport == .bluetooth {
                                    Label("Conectado", systemImage: "checkmark.circle.fill")
                                        .foregroundStyle(.green)
                                        .font(.caption)
                                } else if client.selectedBleDeviceID == device.id {
                                    HStack(spacing: 6) {
                                        ProgressView().controlSize(.small)
                                        Text("Conectando…").font(.caption)
                                    }
                                } else {
                                    Button("Conectar") {
                                        if connectionModeRaw == WireConnectionMode.wifi.rawValue
                                            || connectionModeRaw == WireConnectionMode.usb.rawValue {
                                            connectionModeRaw = WireConnectionMode.automatic.rawValue
                                        }
                                        client.selectBleDevice(device.id)
                                    }
                                    .controlSize(.small)
                                }
                            }
                            .padding(8)
                            .background(Color(nsColor: .controlBackgroundColor))
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                        }
                    }
                }
            } header: {
                Text("Bluetooth").font(.headline)
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                Text("Permisos").font(.headline)
                HStack {
                    Text("Accesibilidad, Bluetooth, red local, micrófono y grabación de pantalla.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Revisar permisos…") {
                        dismiss()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                            showPermissions = true
                        }
                    }
                    .controlSize(.small)
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                Text("Modo de conexión").font(.headline)
                Picker("Conexión", selection: $connectionModeRaw) {
                    ForEach(WireConnectionMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode.rawValue)
                    }
                }
                .pickerStyle(.segmented)
                .onChange(of: connectionModeRaw) { raw in
                    client.setConnectionMode(WireConnectionMode(rawValue: raw) ?? .automatic,
                                             startImmediately: autoConnectEnabled)
                }
                Toggle("Intentar conectar siempre (WiFi/USB/Bluetooth)", isOn: $autoConnectEnabled)
                    .toggleStyle(.checkbox)
                    .font(.caption)
                    .onChange(of: autoConnectEnabled) { enabled in
                        client.setAutoConnect(enabled)
                    }
                if let mode = client.activeTransport {
                    Text("Transporte activo ahora: \(mode.displayName)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()
        }
        .padding(20)
        .frame(width: 480, height: 540)
    }
}

private struct MacPeripheralToggle: View {
    let title: String
    let subtitle: String
    let systemImage: String
    @Binding var isActive: Bool
    let tint: Color
    let onToggle: () -> Void

    var body: some View {
        Button {
            isActive.toggle()
            onToggle()
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: systemImage)
                        .font(.title2)
                        .foregroundStyle(isActive ? tint : .secondary)
                    Spacer()
                    Circle()
                        .fill(isActive ? tint : Color.secondary.opacity(0.3))
                        .frame(width: 8, height: 8)
                }
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isActive ? tint.opacity(0.12) : Color(nsColor: .windowBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(isActive ? tint : Color.secondary.opacity(0.2), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }
}

private struct SensorStatusRow: View {
    let name: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(name)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(.caption, design: .monospaced))
                .monospacedDigit()
        }
    }
}

private struct CameraWindowView: View {
    @Binding var image: NSImage?
    @Binding var isFront: Bool

    var body: some View {
        ZStack {
            if let img = image {
                Image(nsImage: img)
                    .resizable()
                    .scaledToFit()
            } else {
                Text("Esperando vídeo...")
                    .foregroundStyle(.secondary)
            }
        }
        .frame(minWidth: 320, maxWidth: .infinity, minHeight: 240, maxHeight: .infinity)
        .background(Color.black)
        .onChange(of: image?.size ?? .zero) { newSize in
            guard newSize.width > 0, newSize.height > 0,
                  let win = NSApp.windows.first(where: { $0.title.hasPrefix("Cámara") }) else { return }
            let isImageLandscape = newSize.width > newSize.height
            let contentSize = win.contentLayoutRect.size
            let isWindowLandscape = contentSize.width > contentSize.height
            if isImageLandscape != isWindowLandscape {
                win.setContentSize(NSSize(width: contentSize.height, height: contentSize.width))
            }
        }
    }
}

#Preview {
    ContentView()
}
