//
//  ContentView.swift
//  Sensores Iphone
//
//  Muestra los sensores expuestos por SensorService, conecta por WiFi con el Mac
//  y permite controlar los periféricos (micrófono, altavoz, cámara) y el Trackpad.
//

import SwiftUI
import AVFoundation
import SensoresCore

struct ContentView: View {
    @StateObject private var sensorService = SensorService()
    @StateObject private var server = PhoneServerTransport()
    @StateObject private var cameraService = CameraService()
    @StateObject private var audioService = PhoneAudioService()

    @AppStorage("isMicActive") private var isMicActive = false
    @AppStorage("isSpeakerActive") private var isSpeakerActive = false
    @AppStorage("isCameraActive") private var isCameraActive = false
    @AppStorage("isFrontCamera") private var isFrontCamera = false
    // Volátil a propósito: al arrancar siempre se muestra la pantalla principal,
    // nunca el trackpad de la sesión anterior. El Mac puede activarlo en sesión.
    @State private var isTrackpadActive = false
    @State private var isKeyboardMode = false
    @State private var isTrackpadLandscape = false
    @State private var currentZoom: CGFloat = 1.0
    @AppStorage("isSensorsEnabled") private var isSensorsEnabled = true
    @AppStorage("speakerVolume") private var speakerVolume: Double = 1.0
    @State private var showInfo = false

    private let sensorIds = [
        "userAcceleration", "gravity", "motion"
    ]
    private let sendTimer = Timer.publish(every: 0.05, on: .main, in: .common).autoconnect()

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    // Tarjeta de estado de conexión
                    HStack {
                        Circle()
                            .fill(server.isConnected ? Color.green : Color.orange)
                            .frame(width: 10, height: 10)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(server.statusText)
                                .font(.subheadline.weight(.medium))
                            if !server.localIPAddress.isEmpty {
                                Text("IP: \(server.localIPAddress):50505")
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Text(server.connectedTransportsText)
                            .font(.caption)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.blue.opacity(0.15))
                            .foregroundStyle(.blue)
                            .clipShape(Capsule())
                    }
                    .padding()
                    .frame(maxWidth: .infinity)
                    .background(Color(.secondarySystemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 16))

                    // Controles de periféricos
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Periféricos para Mac")
                            .font(.headline)

                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                            PeripheralButton(
                                title: "Micrófono",
                                systemImage: isMicActive ? "mic.fill" : "mic",
                                isActive: isMicActive,
                                tint: .red
                            ) {
                                isMicActive.toggle()
                                audioService.setMic(active: isMicActive)
                                server.send(.peripheralState(peripheral: "mic", active: isMicActive))
                            }

                            PeripheralButton(
                                title: "Altavoz",
                                systemImage: isSpeakerActive ? "speaker.wave.3.fill" : "speaker.wave.2",
                                isActive: isSpeakerActive,
                                tint: .blue
                            ) {
                                isSpeakerActive.toggle()
                                audioService.setSpeaker(active: isSpeakerActive)
                                server.send(.peripheralState(peripheral: "speaker", active: isSpeakerActive))
                            }

                            PeripheralButton(
                                title: "Cámara",
                                systemImage: isCameraActive ? "camera.fill" : "camera",
                                isActive: isCameraActive,
                                tint: .purple
                            ) {
                                isCameraActive.toggle()
                                if isCameraActive { cameraService.start() } else { cameraService.stop() }
                                server.send(.peripheralState(peripheral: "camera", active: isCameraActive))
                            }

                            PeripheralButton(
                                title: "Trackpad",
                                systemImage: isTrackpadActive ? "hand.tap.fill" : "hand.tap",
                                isActive: isTrackpadActive,
                                tint: .orange
                            ) {
                                isTrackpadActive.toggle()
                                server.send(.peripheralState(peripheral: "trackpad", active: isTrackpadActive))
                            }
                        }

                        if !cameraService.availableLenses.isEmpty {
                            Menu {
                                ForEach(cameraService.availableLenses, id: \.id) { lens in
                                    Button(lens.name) {
                                        cameraService.selectLens(id: lens.id)
                                    }
                                }
                            } label: {
                                Label("Elegir lente de cámara", systemImage: "camera.aperture")
                                    .font(.subheadline)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 10)
                                    .background(Color(.tertiarySystemBackground))
                                    .clipShape(RoundedRectangle(cornerRadius: 10))
                            }
                        }
                    }
                    .padding()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(.secondarySystemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 16))

                    // Vista previa de cámara en iOS con zoom 2 dedos y captura
                    if isCameraActive {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text("Vista previa de cámara")
                                    .font(.headline)
                                Spacer()
                                Text(String(format: "%.1fx", currentZoom))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }

                            ZStack {
                                if let img = cameraService.latestFrameImage {
                                    Image(uiImage: img)
                                        .resizable()
                                        .scaledToFit()
                                        .frame(maxWidth: .infinity, maxHeight: 260)
                                        .clipShape(RoundedRectangle(cornerRadius: 12))
                                } else {
                                    RoundedRectangle(cornerRadius: 12)
                                        .fill(Color(.tertiarySystemBackground))
                                        .frame(height: 180)
                                        .overlay(ProgressView())
                                }
                            }
                            .gesture(
                                MagnificationGesture()
                                    .onChanged { val in
                                        let next = max(1.0, min(currentZoom * val, 10.0))
                                        cameraService.setZoom(next)
                                    }
                                    .onEnded { val in
                                        currentZoom = max(1.0, min(currentZoom * val, 10.0))
                                    }
                            )

                            Button {
                                if let data = cameraService.latestJpegData {
                                    server.send(.capturedPhoto(data))
                                }
                            } label: {
                                Label("Sacar y enviar foto al Mac", systemImage: "camera.circle.fill")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                        }
                        .padding()
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(.secondarySystemBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 16))
                    }

                    // Tarjeta fija de sensores
                    VStack(alignment: .leading, spacing: 12) {
                        Toggle("Sensores en tiempo real", isOn: $isSensorsEnabled)
                            .font(.headline)
                            .onChange(of: isSensorsEnabled) { _, active in
                                if active { sensorService.start() } else { sensorService.stop() }
                            }

                        ForEach(sensorIds, id: \.self) { id in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(id)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)

                                if let value = sensorService.latestSamples[id] {
                                    Text(describe(value))
                                        .font(.system(.subheadline, design: .monospaced))
                                        .monospacedDigit()
                                        .lineLimit(1)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                } else {
                                    Text("Sin datos")
                                        .font(.system(.subheadline, design: .monospaced))
                                        .foregroundStyle(.tertiary)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color(.tertiarySystemBackground))
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                        }
                    }
                    .padding()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(.secondarySystemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                }
                .padding()
            }
            .navigationTitle("Sensores iPhone")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showInfo = true
                    } label: {
                        Image(systemName: "info.circle")
                    }
                }
            }
        }
        .fullScreenCover(isPresented: $isTrackpadActive) {
            ZStack {
                if isKeyboardMode {
                    RemoteKeyboardView { keyCode, modifiers in
                        server.send(.keyPress(keyCode: keyCode, modifiers: modifiers))
                    }
                    .padding(.bottom, 60)
                } else {
                    FullScreenTrackpadView(
                        onMove: { dx, dy in server.send(.mouseMove(dx: dx, dy: dy)) },
                        onClick: { btn in server.send(.mouseClick(button: btn)) },
                        onScroll: { dx, dy in server.send(.mouseScroll(dx: dx, dy: dy)) },
                        onFiveFingerExit: {
                            isTrackpadActive = false
                            server.send(.peripheralState(peripheral: "trackpad", active: false))
                        }
                    )
                    .ignoresSafeArea()
                }

                VStack {
                    Spacer()

                    HStack(spacing: 12) {
                        if !isKeyboardMode {
                            Text("1 dedo: mover/tap • 2 dedos: scroll • 2 dedos 1s: clic der. • 5 dedos: salir")
                                .font(.caption2)
                                .lineLimit(2)
                                .allowsHitTesting(false)
                        } else {
                            Spacer()
                        }
                        Button(isTrackpadLandscape ? "Vertical" : "Horizontal") {
                            isTrackpadLandscape.toggle()
                            if let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene {
                                let mask: UIInterfaceOrientationMask = isTrackpadLandscape ? .landscapeRight : .portrait
                                scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask))
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button(isKeyboardMode ? "Trackpad" : "Teclado") {
                            isKeyboardMode.toggle()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)

                        Button("Salir") {
                            isTrackpadActive = false
                            server.send(.peripheralState(peripheral: "trackpad", active: false))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(.ultraThinMaterial)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .padding(.horizontal)
                    .padding(.bottom, 8)
                }
            }
        }
        .sheet(isPresented: $showInfo) {
            NavigationStack {
                List {
                    Section("Conexión") {
                        Text("Asegúrate de que el iPhone y el Mac estén en la misma red WiFi. La conexión se realiza automáticamente.")
                    }
                    Section("Gestos del Trackpad") {
                        Label("1 dedo: mover el cursor", systemImage: "hand.point.up.left")
                        Label("Tap con 1 dedo: clic izquierdo", systemImage: "hand.tap")
                        Label("2 dedos arriba/abajo: scroll (ruleta)", systemImage: "arrow.up.arrow.down")
                        Label("2 dedos mantenidos 1s: clic secundario", systemImage: "contextualmenu.and.cursorarrow")
                        Label("Tocar con 5 dedos: salir del Trackpad", systemImage: "hand.raised")
                    }
                    Section("Periféricos") {
                        Label("Micrófono: envía tu voz al Mac.", systemImage: "mic")
                        Label("Altavoz: reproduce en el iPhone el audio enviado desde el Mac.", systemImage: "speaker.wave.2")
                        Label("Cámara: envía vídeo en directo al Mac.", systemImage: "camera")
                    }
                }
                .navigationTitle("Cómo funciona")
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Cerrar") { showInfo = false }
                    }
                }
            }
        }
        .onAppear {
            isTrackpadActive = false
            AVCaptureDevice.requestAccess(for: .video) { _ in }
            AVAudioApplication.requestRecordPermission { _ in }
            if isSensorsEnabled { sensorService.start() }
            if isMicActive { audioService.setMic(active: true) }
            if isSpeakerActive { audioService.setSpeaker(active: true) }
            if isCameraActive { cameraService.start() }
            cameraService.onFrame = { data in
                server.send(.cameraFrame(data))
            }
            audioService.onMicData = { data in
                server.send(.audioData(data))
            }
            server.onMessage = { msg in
                switch msg {
                case .peripheralState(let peripheral, let active):
                    switch peripheral {
                    case "mic":
                        isMicActive = active
                        audioService.setMic(active: active)
                    case "speaker":
                        isSpeakerActive = active
                        audioService.setSpeaker(active: active)
                    case "camera":
                        isCameraActive = active
                        if active { cameraService.start() } else { cameraService.stop() }
                    case "trackpad":
                        isTrackpadActive = active
                    default:
                        break
                    }
                case .cameraPosition(let front):
                    isFrontCamera = front
                    cameraService.switchCamera(front: front)
                case .selectLens(let id):
                    cameraService.selectLens(id: id)
                case .setZoom(let factor):
                    currentZoom = factor
                    cameraService.setZoom(factor)
                case .audioData(let data):
                    audioService.playIncomingAudio(data)
                default:
                    break
                }
            }
            server.start()
        }
        .onChange(of: server.isConnected) { _, connected in
            if connected {
                let lenses = cameraService.availableLenses.map { CameraLensInfo(id: $0.id, name: $0.name) }
                server.send(.cameraLenses(lenses))
            }
        }
        .onReceive(sendTimer) { _ in
            if case .gravity(let gx, let gy, _) = sensorService.latestSamples["gravity"] {
                cameraService.updateOrientation(gravityX: gx, gravityY: gy)
            }
            guard server.isConnected, isSensorsEnabled else { return }
            for id in sensorIds {
                if let value = sensorService.latestSamples[id] {
                    server.send(.sensorSample(SensorSample(sensorId: id, timestamp: Date(), value: value)))
                }
            }
        }
    }

    private func fmt(_ v: Double) -> String {
        String(format: "%+.2f", v)
    }

    func describe(_ value: SensorValue) -> String {
        switch value {
        case .acceleration(let x, let y, let z):
            return "x:\(fmt(x))  y:\(fmt(y))  z:\(fmt(z))"
        case .rotation(let x, let y, let z):
            return "x:\(fmt(x))  y:\(fmt(y))  z:\(fmt(z))"
        case .magneticField(let x, let y, let z):
            return "x:\(fmt(x))  y:\(fmt(y))  z:\(fmt(z))"
        case .userAcceleration(let x, let y, let z):
            return "x:\(fmt(x))  y:\(fmt(y))  z:\(fmt(z))"
        case .gravity(let x, let y, let z):
            return "x:\(fmt(x))  y:\(fmt(y))  z:\(fmt(z))"
        case .attitude(let pitch, let roll, let yaw):
            return "p:\(fmt(pitch))  r:\(fmt(roll))  y:\(fmt(yaw))"
        case .barometer(let pressure, let altitude):
            return "P:\(fmt(pressure))  Alt:\(fmt(altitude))"
        case .pedometer(let steps, let activity):
            return "pasos:\(steps)  act:\(activity)"
        case .thermalState(let level):
            return "nivel:\(level)"
        case .depth(let depth):
            return "píxeles:\(depth.count)"
        case .proximity(let isNear):
            return "cerca:\(isNear)"
        case .light(let intensity):
            return "intensidad:\(fmt(intensity))"
        case .blendShapes(let coefficients):
            return "blendshapes:\(coefficients.count)"
        case .location(let coordinate, let altitude):
            return "coord:\(coordinate)  alt:\(fmt(altitude))"
        case .nfc(let event):
            return "evento:\(event)"
        case .audio(let frame):
            return "audio frames:\(frame.count)"
        }
    }
}

private struct PeripheralButton: View {
    let title: String
    let systemImage: String
    let isActive: Bool
    let tint: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                Image(systemName: systemImage)
                    .font(.title2)
                Text(title)
                    .font(.subheadline.weight(.medium))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
            .background(isActive ? tint.opacity(0.2) : Color(.tertiarySystemBackground))
            .foregroundStyle(isActive ? tint : .primary)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(isActive ? tint : Color.clear, lineWidth: 1.5)
            )
        }
        .buttonStyle(.plain)
    }
}

private struct RemoteKeyboardView: View {
    let onKey: (UInt16, [String]) -> Void
    @State private var activeModifiers: Set<String> = []

    private let modifiersList = [
        ("Fn", "fn"), ("Ctrl", "ctrl"), ("Alt", "alt"), ("AltGr", "altgr"), ("Cmd", "cmd"), ("Shift", "shift")
    ]
    private let fnKeys: [(String, UInt16)] = [
        ("F1", 122), ("F2", 120), ("F3", 99), ("F4", 118), ("F5", 96), ("F6", 97),
        ("F7", 98), ("F8", 100), ("F9", 101), ("F10", 109), ("F11", 103), ("F12", 111)
    ]
    private let specialKeys: [(String, UInt16)] = [
        ("Esc", 53), ("Tab", 48), ("Intro", 36), ("Borrar", 51),
        ("←", 123), ("↑", 126), ("↓", 125), ("→", 124)
    ]
    private let rows: [[(String, UInt16)]] = [
        [("1", 18), ("2", 19), ("3", 20), ("4", 21), ("5", 23), ("6", 22), ("7", 26), ("8", 28), ("9", 25), ("0", 29), ("-", 27), ("+", 24)],
        [("Q", 12), ("W", 13), ("E", 14), ("R", 15), ("T", 17), ("Y", 16), ("U", 32), ("I", 34), ("O", 31), ("P", 35)],
        [("A", 0), ("S", 1), ("D", 2), ("F", 3), ("G", 5), ("H", 4), ("J", 38), ("K", 40), ("L", 37), ("Ñ", 41)],
        [("Z", 6), ("X", 7), ("C", 8), ("V", 9), ("B", 11), ("N", 45), ("M", 46), (",", 43), (".", 47), ("/", 44)]
    ]

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                Text("Teclado Remoto")
                    .font(.headline)

                // Modificadores combinables
                HStack(spacing: 6) {
                    ForEach(modifiersList, id: \.1) { title, id in
                        let isOn = activeModifiers.contains(id)
                        Button(title) {
                            if isOn { activeModifiers.remove(id) } else { activeModifiers.insert(id) }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(isOn ? .orange : .gray.opacity(0.4))
                        .controlSize(.small)
                    }
                }

                // Teclas de función F1-F12
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 6), spacing: 6) {
                    ForEach(fnKeys, id: \.0) { label, code in
                        Button(label) { send(code) }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    }
                }

                // Teclas especiales y flechas
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 5), spacing: 6) {
                    ForEach(specialKeys, id: \.0) { label, code in
                        Button(label) { send(code) }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    }
                }

                // Letras, números y símbolos
                ForEach(0..<rows.count, id: \.self) { r in
                    HStack(spacing: 4) {
                        ForEach(rows[r], id: \.0) { char, code in
                            Button(char) { send(code) }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .background(Color(.secondarySystemBackground))
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                        }
                    }
                }

                // Barra espaciadora abajo
                Button("Espacio") { send(49) }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(Color(.secondarySystemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            }
            .padding()
        }
    }

    private func send(_ code: UInt16) {
        onKey(code, Array(activeModifiers))
    }
}

#Preview {
    ContentView()
}
