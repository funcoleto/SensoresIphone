import Foundation
import Network
import Combine
import CoreBluetooth
#if canImport(Darwin)
import Darwin
#endif

public struct CameraLensInfo: Codable, Hashable, Sendable {
    public let id: String
    public let name: String
    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

public enum WireMessage: Codable, @unchecked Sendable {
    case sensorSample(SensorSample)
    case peripheralState(peripheral: String, active: Bool)
    case mouseMove(dx: Double, dy: Double)
    case mouseClick(button: String)
    case mouseScroll(dx: Double, dy: Double)
    case audioData(Data)
    case cameraFrame(Data)
    case cameraPosition(front: Bool)
    case cameraLenses([CameraLensInfo])
    case selectLens(id: String)
    case setZoom(Double)
    case capturedPhoto(Data)
    case keyPress(keyCode: UInt16, modifiers: [String])
    /// Pulsación/soltado REAL de un modificador (Ctrl, Shift, Cmd…): el Mac lo
    /// reproduce como evento flagsChanged con su virtual key, igual que el
    /// teclado físico. Imprescindible para gestos del sistema como el dictado
    /// por doble pulsación de Control, que no se disparan poniendo flags a otra tecla.
    case modifierPress(modifier: String, pressed: Bool)
    /// Sonda de latencia: el receptor responde `pong` con el mismo id por el mismo transporte.
    case ping(id: UInt32)
    case pong(id: UInt32)
}

/// Transporte por el que puede llegar el iPhone. El Mac mide la latencia de
/// cada candidato con ping/pong y usa automáticamente el de menor latencia.
public enum WireTransportKind: String, CaseIterable, Sendable {
    case wifi = "WiFi"
    case usb = "USB"
    case bluetooth = "Bluetooth"
    public var displayName: String { rawValue }
}

/// Teléfono BLE detectado al escanear desde el Mac (para elegirlo en Configuración).
public struct BleDeviceInfo: Identifiable, Hashable, Sendable {
    public let id: UUID
    public let name: String
    public let rssi: Int
    public init(id: UUID, name: String, rssi: Int) {
        self.id = id
        self.name = name
        self.rssi = rssi
    }
}

/// Modo de conexión elegido por el usuario en el Mac: automático (los tres
/// transportes, gana el de menor latencia) o forzado a uno solo.
public enum WireConnectionMode: String, CaseIterable, Identifiable, Sendable {
    case automatic = "Automático"
    case wifi = "Solo WiFi"
    case usb = "Solo USB"
    case bluetooth = "Solo Bluetooth"

    public var id: String { rawValue }

    /// Transporte permitido en este modo (`nil` = los tres en automático).
    public var kind: WireTransportKind? {
        switch self {
        case .automatic: return nil
        case .wifi: return .wifi
        case .usb: return .usb
        case .bluetooth: return .bluetooth
        }
    }
}

enum WireFraming {
    static let serviceType = "_sensoresiphone._tcp"

    static func encode(_ message: WireMessage) -> Data? {
        guard let payload = try? JSONEncoder().encode(message) else { return nil }
        var length = UInt32(payload.count).bigEndian
        var frame = Data(bytes: &length, count: 4)
        frame.append(payload)
        return frame
    }

    static func receiveNextFrame(on connection: NWConnection, handler: @escaping @Sendable (WireMessage) -> Void, onError: @escaping @Sendable () -> Void) {
        connection.receive(minimumIncompleteLength: 4, maximumLength: 4) { data, _, isComplete, error in
            if let error {
                _ = error
                onError()
                return
            }
            guard let data, data.count == 4 else {
                if isComplete { onError() }
                return
            }
            let length = data.withUnsafeBytes { $0.load(as: UInt32.self).bigEndian }
            guard length > 0, length < 10_000_000 else {
                onError()
                return
            }
            connection.receive(minimumIncompleteLength: Int(length), maximumLength: Int(length)) { payload, _, isComplete2, error2 in
                if let error2 {
                    _ = error2
                    onError()
                    return
                }
                if let payload, let msg = try? JSONDecoder().decode(WireMessage.self, from: payload) {
                    handler(msg)
                }
                if !isComplete2 {
                    receiveNextFrame(on: connection, handler: handler, onError: onError)
                } else {
                    onError()
                }
            }
        }
    }
}

@MainActor
public final class PhoneServerTransport: ObservableObject {
    @Published public private(set) var isConnected = false
    @Published public private(set) var statusText = "Iniciando servidor..."
    @Published public private(set) var localIPAddress = ""
    @Published public private(set) var connectedTransportsText = "TCP"
    public var onMessage: ((WireMessage) -> Void)?

    private var listener: NWListener?
    // Varias conexiones TCP a la vez (WiFi y USB/hotspot): el Mac prueba
    // candidatos en paralelo y se queda con el de menor latencia; solo
    // procesa los mensajes del transporte activo.
    private var connections: [UUID: NWConnection] = [:]
    /// Conexiones que han llegado a .ready. Solo a estas se les escribe: enviar
    /// a una conexión en .waiting/.preparing (ruta imposible, p. ej. el IPv6
    /// link-local de AWDL) genera «error 49 / Socket is not connected» por cada
    /// muestra de sensor y ensucia la consola sin entregar nada.
    private var readyConnectionIDs: Set<UUID> = []
    private var blePeripheral: PhoneBlePeripheral?
    private var wifiPathMonitor: NWPathMonitor?
    private let bleReassembler = FrameReassembler()
    private let queue = DispatchQueue(label: "com.sensoresiphone.server")

    public init() {}

    public func start() {
        startWifiPathMonitor()
        if listener == nil {
        localIPAddress = Self.getWiFiAddress() ?? "Sin IP WiFi"
        do {
            let params = NWParameters.tcp
            params.includePeerToPeer = true
            let listener = try NWListener(using: params, on: 50505)
            listener.service = NWListener.Service(name: "Sensores iPhone", type: WireFraming.serviceType)

            listener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    switch state {
                    case .ready:
                        self.localIPAddress = Self.getWiFiAddress() ?? self.localIPAddress
                        self.statusText = "Esperando al Mac (WiFi/USB/BLE)"
                    case .failed(let err):
                        self.statusText = "Error: \(err.localizedDescription)"
                    default:
                        break
                    }
                }
            }

            listener.newConnectionHandler = { [weak self] conn in
                Task { @MainActor [weak self] in
                    self?.accept(conn)
                }
            }

            listener.start(queue: queue)
            self.listener = listener
        } catch {
            statusText = "No se pudo iniciar: \(error.localizedDescription)"
        }
        }
        startBleIfNeeded()
    }

    private func startBleIfNeeded() {
        guard blePeripheral == nil else { return }
        let ble = PhoneBlePeripheral()
        let reassembler = bleReassembler
        ble.onChunkReceived = { [weak self] data in
            let messages = reassembler.append(data)
            for msg in messages {
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if case .ping(let id) = msg {
                        self.sendBle(.pong(id: id))
                    } else {
                        self.onMessage?(msg)
                    }
                }
            }
        }
        ble.onSubscriptionChange = { [weak self] _ in
            Task { @MainActor [weak self] in self?.refreshConnectedState() }
        }
        blePeripheral = ble
        ble.start()
    }

    private func accept(_ connection: NWConnection) {
        let id = UUID()
        connections[id] = connection

        connection.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch state {
                case .ready:
                    self.readyConnectionIDs.insert(id)
                    self.refreshConnectedState()
                    self.statusText = "Conectado al Mac"
                    self.startReceiving(on: connection, id: id)
                case .failed, .cancelled:
                    self.readyConnectionIDs.remove(id)
                    self.connections.removeValue(forKey: id)
                    self.refreshConnectedState()
                    if !self.isConnected { self.statusText = "Esperando al Mac (WiFi/USB/BLE)" }
                default:
                    break
                }
            }
        }
        connection.start(queue: queue)
    }

    private func startReceiving(on connection: NWConnection, id: UUID) {
        WireFraming.receiveNextFrame(on: connection, handler: { [weak self] msg in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if case .ping(let pingId) = msg {
                    // Responder por la misma conexión que preguntó.
                    if let frame = WireFraming.encode(.pong(id: pingId)) {
                        connection.send(content: frame, completion: .contentProcessed { _ in })
                    }
                } else {
                    self.onMessage?(msg)
                }
            }
        }, onError: { [weak self] in
            Task { @MainActor [weak self] in
                self?.readyConnectionIDs.remove(id)
                self?.connections.removeValue(forKey: id)
                self?.refreshConnectedState()
            }
        })
    }

    private func refreshConnectedState() {
        let ble = blePeripheral?.isSubscribed == true
        let tcpReady = !readyConnectionIDs.isEmpty
        isConnected = tcpReady || ble
        var parts: [String] = []
        if tcpReady { parts.append("WiFi/USB") }
        if ble { parts.append("Bluetooth") }
        connectedTransportsText = parts.isEmpty ? "TCP" : parts.joined(separator: " + ")
    }

    private var pendingMouseDX = 0.0
    private var pendingMouseDY = 0.0
    private var mouseFlushWorkItem: DispatchWorkItem?

    public func send(_ message: WireMessage) {
        // El trackpad genera mouseMove a la frecuencia del gesto (60-120 Hz):
        // acumular y emitir como mucho cada ~16 ms para no saturar ningún
        // transporte (en especial BLE, pensado para mensajes pequeños).
        if case .mouseMove(let dx, let dy) = message {
            pendingMouseDX += dx
            pendingMouseDY += dy
            if mouseFlushWorkItem == nil {
                let work = DispatchWorkItem { [weak self] in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        self.mouseFlushWorkItem = nil
                        let dx = self.pendingMouseDX
                        let dy = self.pendingMouseDY
                        self.pendingMouseDX = 0
                        self.pendingMouseDY = 0
                        if dx != 0 || dy != 0 {
                            self.sendImmediate(.mouseMove(dx: dx, dy: dy))
                        }
                    }
                }
                mouseFlushWorkItem = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.016, execute: work)
            }
            return
        }
        flushPendingMouse()
        sendImmediate(message)
    }

    private func flushPendingMouse() {
        mouseFlushWorkItem?.cancel()
        mouseFlushWorkItem = nil
        let dx = pendingMouseDX
        let dy = pendingMouseDY
        pendingMouseDX = 0
        pendingMouseDY = 0
        if dx != 0 || dy != 0 {
            sendImmediate(.mouseMove(dx: dx, dy: dy))
        }
    }

    private func sendImmediate(_ message: WireMessage) {
        let readyIDs = readyConnectionIDs
        let bleActive = blePeripheral?.isSubscribed == true
        // Sin ninguna vía lista no hay nada que hacer (evita codificar y
        // escribir en conexiones muertas a 20 Hz con las muestras de sensor).
        guard !readyIDs.isEmpty || bleActive else { return }
        guard let frame = WireFraming.encode(message) else { return }
        for (id, conn) in connections where readyIDs.contains(id) {
            conn.send(content: frame, completion: .contentProcessed { _ in })
        }
        // Por BLE solo mensajes pequeños si ya hay TCP: la cámara/audio por
        // BLE fragmentarían en miles de chunks y saturarían el enlace.
        let isLargePayload: Bool
        switch message {
        case .cameraFrame, .capturedPhoto, .audioData:
            isLargePayload = true
        default:
            isLargePayload = false
        }
        if !isLargePayload || readyIDs.isEmpty {
            sendBle(message, frame: frame)
        }
    }

    private func sendBle(_ message: WireMessage) {
        guard let frame = WireFraming.encode(message) else { return }
        blePeripheral?.sendData(frame)
    }

    private func sendBle(_ message: WireMessage, frame: Data) {
        blePeripheral?.sendData(frame)
    }

    private func startWifiPathMonitor() {
        guard wifiPathMonitor == nil else { return }
        let monitor = NWPathMonitor(requiredInterfaceType: .wifi)
        monitor.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                // La IP se lee al arrancar puede no existir aún (WiFi/DHCP
                // tardío): refrescar cuando la interfaz WiFi esté disponible.
                if let address = Self.getWiFiAddress() {
                    self.localIPAddress = address
                }
            }
        }
        monitor.start(queue: queue)
        wifiPathMonitor = monitor
    }

    private static func getWiFiAddress() -> String? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }
        var en0Address: String?
        var fallbackAddress: String?
        for ptr in sequence(first: firstAddr, next: { $0.pointee.ifa_next }) {
            let interface = ptr.pointee
            guard interface.ifa_addr.pointee.sa_family == UInt8(AF_INET) else { continue }
            let name = String(cString: interface.ifa_name)
            guard name != "lo0" else { continue }
            var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            getnameinfo(interface.ifa_addr, socklen_t(interface.ifa_addr.pointee.sa_len), &hostname, socklen_t(hostname.count), nil, socklen_t(0), NI_NUMERICHOST)
            let address = String(cString: hostname)
            guard !address.hasPrefix("127.") else { continue }
            if name == "en0" {
                en0Address = address
            } else if fallbackAddress == nil {
                fallbackAddress = address
            }
        }
        return en0Address ?? fallbackAddress
    }
}

@MainActor
public final class MacClientTransport: ObservableObject {
    @Published public private(set) var isConnected = false
    @Published public private(set) var statusText = "Buscando iPhone..."
    @Published public private(set) var discoveredCount = 0
    /// Transporte activo (el de menor latencia medida) y su latencia en ms.
    @Published public private(set) var activeTransport: WireTransportKind?
    @Published public private(set) var latencyMs: Double?
    /// Última latencia medida por candidato, para mostrar/comparar.
    @Published public private(set) var candidateLatencies: [WireTransportKind: Double] = [:]
    /// Modo de conexión actual (automático o forzado a un transporte).
    @Published public private(set) var connectionMode: WireConnectionMode = .automatic
    /// Teléfonos BLE detectados al escanear (para elegir uno en Configuración).
    @Published public private(set) var discoveredBleDevices: [BleDeviceInfo] = []
    /// Teléfono BLE seleccionado por el usuario en este Mac (persistido).
    @Published public private(set) var selectedBleDeviceID: UUID?
    /// Estado del Bluetooth de este Mac (activado, sin permiso, apagado…).
    @Published public private(set) var bluetoothStateText = "Bluetooth: comprobando…"
    /// Interruptor de Bluetooth (persistido); apagado no se escanea ni conecta por BLE.
    @Published public private(set) var bleEnabled = true
    public var onMessage: ((WireMessage) -> Void)?

    private let bleEnabledKey = "bleEnabled"
    private let bleSelectedIDKey = "bleSelectedPeripheralID"

    private struct Candidate {
        let id: UUID
        let kind: WireTransportKind
        var sendFrame: (Data) -> Void
        var disconnect: () -> Void
    }

    private var browser: NWBrowser?
    private var candidates: [UUID: Candidate] = [:]
    private var tcpConnections: [UUID: NWConnection] = [:]
    private var wifiAttemptTimes: [String: Date] = [:]
    private var knownWiFiEndpoints: [String: NWEndpoint] = [:]
    private var lastWiFiAttemptAt: Date?
    private var bleCentral: MacBleCentral?
    private var bleCandidateId: UUID?
    private let bleReassembler = FrameReassembler()
    private var usbmuxTunnel: UsbmuxTunnel?
    private var usbmuxCandidateId: UUID?
    private var inFlightUsbmux = false
    private var activeCandidateId: UUID?
    private var pendingPings: [UInt32: (candidateId: UUID, sentAt: Date)] = [:]
    private var candidateRegisteredAt: [UUID: Date] = [:]
    private var candidateLastPongAt: [UUID: Date] = [:]
    private var pingCounter: UInt32 = 0
    private var autoEnabled = false
    private var usbRetryWorkItem: DispatchWorkItem?
    private var pingTimer: Timer?
    private var retryTimer: Timer?
    private var inFlightTCP: [String: UUID] = [:]
    private var tcpAttemptTimeouts: [String: DispatchWorkItem] = [:]
    private let queue = DispatchQueue(label: "com.sensoresiphone.client")

    public init() {
        bleEnabled = UserDefaults.standard.object(forKey: bleEnabledKey) as? Bool ?? true
        if let raw = UserDefaults.standard.string(forKey: bleSelectedIDKey) {
            selectedBleDeviceID = UUID(uuidString: raw)
        }
    }

    /// Activa/desactiva el Bluetooth: al apagarlo se deja de escanear y se
    /// corta el candidato BLE; al encenderlo se reanuda el escaneo.
    public func setBluetoothEnabled(_ enabled: Bool) {
        bleEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: bleEnabledKey)
        if enabled {
            startBle()
        } else {
            if let id = bleCandidateId { removeCandidate(id) }
            bleCentral?.stop()
            bleCentral = nil
            bleCandidateId = nil
            bluetoothStateText = "Bluetooth: desactivado en Configuración"
        }
    }

    /// Selecciona un teléfono BLE concreto (este Mac) y conecta a él.
    /// Antes esto podía no hacer nada: si el central BLE no existía (modo
    /// Solo WiFi/USB o auto-connect apagado) el optional-chaining lo saltaba,
    /// y si el modo excluía Bluetooth, startBle tampoco lo creaba.
    public func selectBleDevice(_ id: UUID) {
        selectedBleDeviceID = id
        UserDefaults.standard.set(id.uuidString, forKey: bleSelectedIDKey)
        bleEnabled = true
        UserDefaults.standard.set(true, forKey: bleEnabledKey)
        // Conectar por BLE exige que el modo lo permita (la vista sincroniza
        // el picker con este mismo cambio).
        if connectionMode.kind != nil && connectionMode.kind != .bluetooth {
            connectionMode = .automatic
        }
        let name = discoveredBleDevices.first(where: { $0.id == id })?.name ?? "iPhone"
        bluetoothStateText = "Bluetooth: conectando con \(name)…"
        if let bleCentral {
            bleCentral.selectedPeripheralID = id
            bleCentral.connect(to: id)
        } else {
            // startBle asigna selectedPeripheralID desde selectedBleDeviceID
            // y el escaneo conectará en cuanto se descubra el teléfono.
            startBle()
        }
    }

    /// Vuelve a escanear en busca de teléfonos BLE.
    public func rescanBluetooth() {
        if !bleEnabled {
            setBluetoothEnabled(true)
            if bleCentral != nil { return }
        }
        if connectionMode.kind != nil && connectionMode.kind != .bluetooth {
            connectionMode = .automatic
        }
        bluetoothStateText = "Bluetooth: buscando teléfonos…"
        if let bleCentral {
            bleCentral.startScanning()
        } else {
            // Sin central previo (modo/auto-connect apagados al arrancar)
            // hay que crearlo: el optional-chaining anterior no hacía nada.
            startBle()
        }
    }

    // MARK: Arranque automático (WiFi + USB + Bluetooth en paralelo)

    public func startBrowsing() {
        startAutoConnect()
    }

    private func allows(_ kind: WireTransportKind) -> Bool {
        if kind == .bluetooth && !bleEnabled { return false }
        return connectionMode.kind == nil || connectionMode.kind == kind
    }

    public func startAutoConnect() {
        autoEnabled = true
        startPingTimerIfNeeded()
        startRetryTimerIfNeeded()
        if allows(.wifi) { startBonjour() }
        if allows(.usb) { connectUSB() }
        if allows(.bluetooth) { startBle() }
        if candidates.isEmpty && activeCandidateId == nil {
            if let kind = connectionMode.kind {
                statusText = "Buscando iPhone (\(kind.displayName))..."
            } else {
                statusText = "Buscando iPhone (WiFi/USB/Bluetooth)..."
            }
        }
    }

    /// Fuerza el modo de conexión: para cualquier candidato actual y arranca
    /// solo el transporte elegido (o los tres en automático), incluido el
    /// reintento continuo si estaba activado. Con `startImmediately: false`
    /// solo fija el modo sin conectar (p. ej. al arrancar con el auto-off).
    public func setConnectionMode(_ mode: WireConnectionMode, startImmediately: Bool = true) {
        connectionMode = mode
        stop()
        if startImmediately {
            startAutoConnect()
        }
    }

    /// Interruptor de "intentar conectar siempre": si es false se para todo
    /// (navegador, escaneo BLE, reintentos) hasta volver a activarlo.
    public func setAutoConnect(_ enabled: Bool) {
        if enabled {
            startAutoConnect()
        } else {
            stop()
        }
    }

    private func startRetryTimerIfNeeded() {
        guard retryTimer == nil else { return }
        retryTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.autoEnabled else { return }
                // Reintentos continuos por las vías permitidas en el modo actual.
                if self.allows(.usb), !self.candidates.values.contains(where: { $0.kind == .usb }) {
                    self.connectUSB()
                }
                if self.allows(.wifi), !self.candidates.values.contains(where: { $0.kind == .wifi }) {
                    // Reintentar endpoints ya descubiertos con cadencia (30 s),
                    // sin recrear el navegador: recrearlo disparaba ráfagas de
                    // conexiones contra el listener del iPhone.
                    let now = Date()
                    for (key, endpoint) in self.knownWiFiEndpoints {
                        if let last = self.wifiAttemptTimes[key], now.timeIntervalSince(last) < 30 { continue }
                        self.connectTCP(to: endpoint, kind: .wifi)
                    }
                }
                if self.allows(.bluetooth), self.bleCandidateId == nil {
                    self.startBle()
                }
            }
        }
    }

    private func endpointKey(_ endpoint: NWEndpoint) -> String {
        if case .hostPort(let host, _) = endpoint {
            // Sin scope/interfaz: fe80::x%en0 y fe80::x%awdl0 son el mismo destino.
            return String(describing: host).split(separator: "%").first.map(String.init) ?? "\(endpoint)"
        }
        return "\(endpoint)"
    }

    private func isIPv4Endpoint(_ endpoint: NWEndpoint) -> Bool {
        if case .hostPort(let host, _) = endpoint {
            let text = String(describing: host)
            return text.contains(".") && !text.contains(":")
        }
        return false
    }

    private func startBonjour() {
        browser?.cancel()
        let params = NWParameters.tcp
        params.includePeerToPeer = true
        let browser = NWBrowser(for: .bonjour(type: WireFraming.serviceType, domain: nil), using: params)
        self.browser = browser

        browser.browseResultsChangedHandler = { [weak self] results, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.discoveredCount = results.count
                // Primero endpoints IPv4 (infraestructura); los IPv6/AWDL
                // quedan guardados como respaldo si el IPv4 sigue fallando.
                let sorted = results.sorted { a, b in
                    self.isIPv4Endpoint(a.endpoint) && !self.isIPv4Endpoint(b.endpoint)
                }
                let hasIPv4 = results.contains { self.isIPv4Endpoint($0.endpoint) }
                for result in sorted {
                    let endpoint = result.endpoint
                    let key = self.endpointKey(endpoint)
                    self.knownWiFiEndpoints[key] = endpoint
                    // Con IPv4 disponible no intentar los IPv6 link-local
                    // (AWDL/anpi, sin ruta desde el WiFi del Mac): cada intento
                    // abortado a los pocos segundos deja un RST en el iPhone y
                    // una cascada de «Connection reset by peer» en su consola.
                    // Esos endpoints quedan guardados como respaldo por si el
                    // IPv4 desaparece (los reintentará el temporizador).
                    if hasIPv4 && !self.isIPv4Endpoint(endpoint) { continue }
                    if let last = self.wifiAttemptTimes[key], Date().timeIntervalSince(last) < 30 {
                        continue
                    }
                    self.connectTCP(to: endpoint, kind: .wifi)
                }
            }
        }

        browser.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                if case .failed(let err) = state {
                    self?.statusText = "Error búsqueda: \(err.localizedDescription)"
                }
            }
        }

        browser.start(queue: queue)
    }

    private func startBle() {
        guard allows(.bluetooth) else { return }
        guard bleCentral == nil else {
            bleCentral?.startScanning()
            return
        }
        let ble = MacBleCentral()
        ble.selectedPeripheralID = selectedBleDeviceID
        ble.onStateChange = { [weak self] state in
            let text: String
            switch state {
            case .poweredOn: text = "Bluetooth: activado"
            case .poweredOff: text = "Bluetooth: apagado (enciéndelo en el menú de Bluetooth del Mac)"
            case .unauthorized: text = "Bluetooth: sin permiso (Ajustes del Sistema → Privacidad y seguridad → Bluetooth)"
            case .unsupported: text = "Bluetooth: no compatible con este Mac"
            case .resetting: text = "Bluetooth: reiniciándose…"
            case .unknown: text = "Bluetooth: comprobando…"
            @unknown default: text = "Bluetooth: estado desconocido"
            }
            Task { @MainActor [weak self] in self?.bluetoothStateText = text }
        }
        ble.onDiscovered = { [weak self] id, name, rssi in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let info = BleDeviceInfo(id: id, name: name, rssi: rssi)
                if let idx = self.discoveredBleDevices.firstIndex(where: { $0.id == id }) {
                    self.discoveredBleDevices[idx] = info
                } else {
                    self.discoveredBleDevices.append(info)
                }
            }
        }
        ble.onReady = { [weak self] in
            Task { @MainActor [weak self] in self?.registerBleCandidate() }
        }
        let reassembler = bleReassembler
        ble.onChunkReceived = { [weak self] data in
            let messages = reassembler.append(data)
            Task { @MainActor [weak self] in
                guard let self, let candidateId = self.bleCandidateId else { return }
                for msg in messages { self.handleMessage(msg, from: candidateId) }
            }
        }
        ble.onDisconnected = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, let id = self.bleCandidateId else { return }
                self.removeCandidate(id)
            }
        }
        bleCentral = ble
        ble.startScanning()
    }

    private func registerBleCandidate() {
        guard allows(.bluetooth), let ble = bleCentral, ble.isReady, bleCandidateId == nil else { return }
        let central = ble
        let id = addCandidate(kind: .bluetooth, sendFrame: { central.sendData($0) }, disconnect: { central.stop() })
        bleCandidateId = id
        sendPing(to: id)
    }

    // MARK: Candidatos TCP (WiFi/Bonjour, IP manual y USB)

    /// Interfaz de tethering USB del iPhone en este Mac, si existe: una
    /// interfaz (no loopback/WiFi) con IP en la subred 172.20.10.x que asigna
    /// Compartir Internet. Sin ella, conectar a 172.20.10.1 saldría por la
    /// ruta por defecto (router WiFi) y nunca llegaría al teléfono.
    private func usbTetherInterface() -> (name: String, address: String)? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }
        for ptr in sequence(first: firstAddr, next: { $0.pointee.ifa_next }) {
            let interface = ptr.pointee
            guard interface.ifa_addr.pointee.sa_family == UInt8(AF_INET) else { continue }
            let name = String(cString: interface.ifa_name)
            guard name != "lo0" else { continue }
            var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            getnameinfo(interface.ifa_addr, socklen_t(interface.ifa_addr.pointee.sa_len), &hostname, socklen_t(hostname.count), nil, socklen_t(0), NI_NUMERICHOST)
            let address = String(cString: hostname)
            if address.hasPrefix("172.20.10.") {
                return (name: name, address: address)
            }
        }
        return nil
    }

    public func connectUSB(port: UInt16 = 50505) {
        guard allows(.usb) else { return }
        // Vía A: TCP por la interfaz de Compartir Internet (si existe).
        if usbTetherInterface() != nil {
            connectTCP(host: "172.20.10.1", port: port, kind: .usb)
        }
        // Vía B: túnel usbmuxd directo por el cable, sin hotspot.
        attemptUsbmux(port: port)
        scheduleUsbRetry(port: port)
    }

    private func attemptUsbmux(port: UInt16) {
        guard allows(.usb), !inFlightUsbmux,
              !candidates.values.contains(where: { $0.kind == .usb }) else { return }
        inFlightUsbmux = true
        if connectionMode.kind == .usb {
            statusText = "Buscando por USB (túnel usbmuxd)..."
        }
        DispatchQueue.global(qos: .default).async { [weak self] in
            let result = UsbmuxTunnel.connectUSB(port: port)
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.inFlightUsbmux = false
                switch result {
                case .success(let tunnel):
                    self.registerUsbmuxCandidate(tunnel)
                case .failure(let error):
                    if self.connectionMode.kind == .usb, self.autoEnabled {
                        switch error {
                        case .refused(3):
                            self.statusText = "USB: el iPhone rechaza el puerto 50505 (app cerrada o en segundo plano; ábrela en primer plano)"
                        case .noDevice:
                            self.statusText = "USB: ningún iPhone por USB (usbmuxd), reintentando..."
                        default:
                            self.statusText = "USB: túnel usbmuxd no disponible, reintentando..."
                        }
                    }
                }
            }
        }
    }

    private func registerUsbmuxCandidate(_ tunnel: UsbmuxTunnel) {
        guard usbmuxCandidateId == nil else { return }
        let id = addCandidate(kind: .usb, sendFrame: { tunnel.send($0) }, disconnect: { tunnel.close() })
        usbmuxCandidateId = id
        usbmuxTunnel = tunnel
        // Reensamblador nuevo por túnel: un frame parcial del túnel anterior
        // no debe contaminar el stream del nuevo.
        let reassembler = FrameReassembler()
        tunnel.onData = { [weak self] data in
            let messages = reassembler.append(data)
            Task { @MainActor [weak self] in
                guard let self, self.candidates[id] != nil else { return }
                for msg in messages { self.handleMessage(msg, from: id) }
            }
        }
        tunnel.onClose = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.usbmuxTunnel === tunnel { self.usbmuxTunnel = nil }
                if self.usbmuxCandidateId == id { self.usbmuxCandidateId = nil }
                self.removeCandidate(id)
            }
        }
        tunnel.startReading()
        sendPing(to: id)
    }

    public func connectManual(host: String, port: UInt16 = 50505) {
        autoEnabled = true
        startPingTimerIfNeeded()
        connectTCP(host: host, port: port, kind: .wifi)
    }

    private func connectTCP(host: String, port: UInt16, kind: WireTransportKind) {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let nwPort = NWEndpoint.Port(rawValue: port) else { return }
        connectTCP(to: .hostPort(host: NWEndpoint.Host(trimmed), port: nwPort), kind: kind)
    }

    private func connectTCP(to endpoint: NWEndpoint, kind: WireTransportKind) {
        guard allows(kind) else { return }
        let key = "\(kind)|\(endpoint)"
        if kind == .wifi {
            // Como máximo un intento WiFi cada 5 s y uno por endpoint cada
            // 30 s: evita inundar el listener del iPhone (cada intento
            // abortado deja un RST en su consola) cuando Bonjour anuncia
            // varios endpoints (IPv4 + varios IPv6 link-local).
            let now = Date()
            if let lastWiFiAttemptAt, now.timeIntervalSince(lastWiFiAttemptAt) < 5 { return }
            let endpointKey = self.endpointKey(endpoint)
            if let last = wifiAttemptTimes[endpointKey], now.timeIntervalSince(last) < 30 { return }
            lastWiFiAttemptAt = now
            wifiAttemptTimes[endpointKey] = now
        }
        guard inFlightTCP[key] == nil,
              !tcpConnections.values.contains(where: { "\($0.endpoint)" == "\(endpoint)" }) else { return }
        let token = UUID()
        inFlightTCP[key] = token
        if kind == .usb || (connectionMode.kind == .usb) {
            statusText = "Buscando por USB (172.20.10.1)..."
        }
        let params = NWParameters.tcp
        if kind == .usb {
            // Forzar salida por la interfaz cableada (tethering USB), no por
            // la ruta por defecto: si no hay interfaz cableada válida, la
            // conexión espera y caduca con el timeout del intento.
            params.requiredInterfaceType = .wiredEthernet
        }
        let conn = NWConnection(to: endpoint, using: params)
        var candidateId: UUID?

        // Timeout por intento: sin esto, un NWConnection en .waiting (p. ej.
        // sin ruta USB) bloquea para siempre los reintentos (inFlightTCP).
        let timeout = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.inFlightTCP[key] == token else { return }
                conn.cancel()
            }
        }
        tcpAttemptTimeouts[key] = timeout
        // 8 s (antes 4): rutas AWDL/enlace-local tardan en resolver; cancelar
        // antes de tiempo solo genera resets en el iPhone sin ningún intento útil.
        DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: timeout)

        conn.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch state {
                case .ready:
                    if self.inFlightTCP[key] == token {
                        self.inFlightTCP.removeValue(forKey: key)
                        self.tcpAttemptTimeouts.removeValue(forKey: key)?.cancel()
                    }
                    if candidateId == nil {
                        let id = self.addCandidate(
                            kind: kind,
                            sendFrame: { [weak conn] data in conn?.send(content: data, completion: .contentProcessed { _ in }) },
                            disconnect: { conn.cancel() }
                        )
                        candidateId = id
                        self.tcpConnections[id] = conn
                        self.startReceiving(on: conn, candidateId: id)
                        self.sendPing(to: id)
                    }
                case .failed, .cancelled:
                    if self.inFlightTCP[key] == token {
                        self.inFlightTCP.removeValue(forKey: key)
                        self.tcpAttemptTimeouts.removeValue(forKey: key)?.cancel()
                    }
                    if kind == .usb, self.connectionMode.kind == .usb, self.autoEnabled {
                        self.statusText = "USB no disponible (172.20.10.1), reintentando..."
                    }
                    if let id = candidateId {
                        candidateId = nil
                        self.tcpConnections.removeValue(forKey: id)
                        self.removeCandidate(id)
                    }
                default:
                    break
                }
            }
        }
        conn.start(queue: queue)
    }

    private func scheduleUsbRetry(port: UInt16) {
        usbRetryWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.autoEnabled, self.allows(.usb),
                      !self.candidates.values.contains(where: { $0.kind == .usb }) else { return }
                self.connectUSB(port: port)
            }
        }
        usbRetryWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: work)
    }

    // MARK: Ping / medición de latencia y selección del mejor transporte

    private func startPingTimerIfNeeded() {
        guard pingTimer == nil else { return }
        pingTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let now = Date()
                for id in Array(self.candidates.keys) {
                    // Candidato que nunca respondió o dejó de responder (>5 s):
                    // conexión a medio abrir — cerrar y reintentar por otra vía.
                    let registeredAt = self.candidateRegisteredAt[id] ?? now
                    let lastPong = self.candidateLastPongAt[id]
                    let stale = lastPong.map { now.timeIntervalSince($0) > 5 }
                        ?? (now.timeIntervalSince(registeredAt) > 5)
                    if stale {
                        self.candidates[id]?.disconnect()
                        self.removeCandidate(id)
                        continue
                    }
                    self.sendPing(to: id)
                }
            }
        }
    }

    private func sendPing(to candidateId: UUID) {
        guard let candidate = candidates[candidateId],
              let frame = WireFraming.encode(.ping(id: nextPingId(candidateId: candidateId))) else { return }
        candidate.sendFrame(frame)
    }

    private func nextPingId(candidateId: UUID) -> UInt32 {
        pingCounter &+= 1
        pendingPings[pingCounter] = (candidateId: candidateId, sentAt: Date())
        return pingCounter
    }

    private func handleMessage(_ message: WireMessage, from candidateId: UUID) {
        guard let candidate = candidates[candidateId] else { return }
        switch message {
        case .pong(let id):
            guard let pending = pendingPings.removeValue(forKey: id), pending.candidateId == candidateId else { return }
            candidateLastPongAt[candidateId] = Date()
            let rttMs = Date().timeIntervalSince(pending.sentAt) * 1000
            candidateLatencies[candidate.kind] = rttMs
            activateIfBest(candidateId: candidateId, rttMs: rttMs)
        case .ping(let id):
            if let frame = WireFraming.encode(.pong(id: id)) { candidate.sendFrame(frame) }
        default:
            // Solo se entrega a la app lo que llega por el transporte activo;
            // el resto de candidatos quedan en segundo plano sondeando latencia.
            guard candidateId == activeCandidateId else { return }
            // Nada de payloads grandes por BLE: saturan el enlace y congelan la UI.
            if candidate.kind == .bluetooth {
                switch message {
                case .cameraFrame, .capturedPhoto, .audioData:
                    return
                default:
                    break
                }
            }
            // Última barrera anti-duplicados (ver isDuplicateDelivery).
            guard !isDuplicateDelivery(message) else { return }
            onMessage?(message)
        }
    }

    private var lastDeliveredEvents: [String: Date] = [:]

    /// El iPhone envía cada evento por todas las conexiones abiertas (WiFi +
    /// USB + BLE). Aunque solo se entrega lo del transporte activo, en el
    /// instante de un cambio de activo el mismo evento puede llegar dos veces
    /// (una por cada vía). Se descartan las repeticiones idénticas de eventos
    /// únicos dentro de una ventana corta; un gesto humano repetido (tocar
    /// Borrar o hacer clic dos veces) tarda más que esa ventana.
    private func isDuplicateDelivery(_ message: WireMessage) -> Bool {
        let key: String
        let window: TimeInterval
        switch message {
        case .keyPress(let keyCode, let modifiers):
            key = "k\(keyCode)|\(modifiers.sorted().joined(separator: ","))"
            window = 0.18
        case .mouseClick(let button):
            key = "c\(button)"
            window = 0.18
        case .mouseScroll(let dx, let dy):
            key = "s\(dx)|\(dy)"
            window = 0.1
        default:
            return false
        }
        let now = Date()
        if let last = lastDeliveredEvents[key], now.timeIntervalSince(last) < window {
            return true
        }
        lastDeliveredEvents[key] = now
        if lastDeliveredEvents.count > 200 {
            lastDeliveredEvents = lastDeliveredEvents.filter { now.timeIntervalSince($0.value) < 1 }
        }
        return false
    }

    private func activateIfBest(candidateId: UUID, rttMs: Double) {
        guard let candidate = candidates[candidateId] else { return }
        if activeCandidateId == nil {
            activate(candidateId: candidateId, rttMs: rttMs)
            return
        }
        if candidateId == activeCandidateId {
            // Ya es el activo: actualizar latencia/estado con este pong.
            activate(candidateId: candidateId, rttMs: rttMs)
            return
        }
        guard let activeId = activeCandidateId,
              let active = candidates[activeId] else { return }
        // BLE es el último recurso: nunca desplaza a un candidato TCP conectado,
        // y cualquier TCP desplaza a BLE en cuanto responde al ping.
        if candidate.kind == .bluetooth && candidates.values.contains(where: { $0.kind != .bluetooth }) {
            return
        }
        if active.kind == .bluetooth && candidate.kind != .bluetooth {
            activate(candidateId: candidateId, rttMs: rttMs)
            return
        }
        // Transporte TCP «pegajoso»: una vez activo WiFi o USB no se cambia al
        // otro por una mejor latencia momentánea. El iPhone retransmite cada
        // evento por TODAS las vías, y un salto de activo entre la llegada por
        // una vía y por la otra entregaba el mismo evento dos veces (tecla
        // Borrar o clic repetidos). Solo se cambia si el activo desaparece
        // (removeCandidate elige el siguiente) o si el activo era BLE.
        _ = active
        return
    }

    private func activate(candidateId: UUID, rttMs: Double) {
        guard let candidate = candidates[candidateId] else { return }
        activeCandidateId = candidateId
        activeTransport = candidate.kind
        isConnected = true
        if rttMs > 0 {
            latencyMs = rttMs
            statusText = "Conectado por \(candidate.kind.displayName) · \(Int(rttMs.rounded())) ms"
        } else {
            latencyMs = nil
            statusText = "Conectado por \(candidate.kind.displayName)"
        }
    }

    private func addCandidate(kind: WireTransportKind, sendFrame: @escaping (Data) -> Void, disconnect: @escaping () -> Void) -> UUID {
        let id = UUID()
        candidates[id] = Candidate(id: id, kind: kind, sendFrame: sendFrame, disconnect: disconnect)
        candidateRegisteredAt[id] = Date()
        // No anunciarse como conectado todavía: solo el primer pong activa el
        // candidato (activateIfBest). Un túnel/USB medio abierto no debe
        // mostrar «Conectado» si el iPhone no responde.
        return id
    }

    private func removeCandidate(_ id: UUID) {
        guard let removed = candidates.removeValue(forKey: id) else { return }
        pendingPings = pendingPings.filter { $0.value.candidateId != id }
        candidateRegisteredAt.removeValue(forKey: id)
        candidateLastPongAt.removeValue(forKey: id)
        if bleCandidateId == id { bleCandidateId = nil }
        if usbmuxCandidateId == id { usbmuxCandidateId = nil }
        if activeCandidateId == id {
            activeCandidateId = nil
            // Elegir el candidato restante que sí ha respondido, de menor latencia.
            let best = candidates.values
                .filter { candidateLastPongAt[$0.id] != nil }
                .min { a, b in
                    (candidateLatencies[a.kind] ?? .greatestFiniteMagnitude) < (candidateLatencies[b.kind] ?? .greatestFiniteMagnitude)
                }
            if let best {
                activate(candidateId: best.id, rttMs: candidateLatencies[best.kind] ?? 0)
            } else {
                isConnected = false
                activeTransport = nil
                latencyMs = nil
                if autoEnabled {
                    statusText = connectionMode.kind.map { "Buscando iPhone (\($0.displayName))..." }
                        ?? "Buscando iPhone (WiFi/USB/Bluetooth)..."
                } else {
                    statusText = "Desconectado"
                }
            }
            _ = removed
        }
    }

    private func startReceiving(on connection: NWConnection, candidateId: UUID) {
        WireFraming.receiveNextFrame(on: connection, handler: { [weak self] msg in
            Task { @MainActor [weak self] in
                self?.handleMessage(msg, from: candidateId)
            }
        }, onError: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.tcpConnections.removeValue(forKey: candidateId)
                self.removeCandidate(candidateId)
            }
        })
    }

    public func stop() {
        autoEnabled = false
        usbRetryWorkItem?.cancel()
        usbRetryWorkItem = nil
        pingTimer?.invalidate()
        pingTimer = nil
        retryTimer?.invalidate()
        retryTimer = nil
        tcpAttemptTimeouts.values.forEach { $0.cancel() }
        tcpAttemptTimeouts.removeAll()
        inFlightTCP.removeAll()
        browser?.cancel()
        browser = nil
        let all = candidates
        candidates.removeAll()
        all.values.forEach { $0.disconnect() }
        tcpConnections.removeAll()
        bleCentral?.stop()
        bleCentral = nil
        bleCandidateId = nil
        // La lista visible era de la instancia descartada: se repuebla al
        // volver a escanear (mostrarla tal cual llevaba a «Conectar» sin efecto).
        discoveredBleDevices = []
        usbmuxTunnel?.close()
        usbmuxTunnel = nil
        usbmuxCandidateId = nil
        inFlightUsbmux = false
        activeCandidateId = nil
        pendingPings.removeAll()
        candidateRegisteredAt.removeAll()
        candidateLastPongAt.removeAll()
        wifiAttemptTimes.removeAll()
        knownWiFiEndpoints.removeAll()
        lastWiFiAttemptAt = nil
        candidateLatencies = [:]
        isConnected = false
        activeTransport = nil
        latencyMs = nil
        statusText = "Desconectado"
    }

    public func send(_ message: WireMessage) {
        guard let activeId = activeCandidateId,
              let candidate = candidates[activeId],
              let frame = WireFraming.encode(message) else { return }
        candidate.sendFrame(frame)
    }
}

/// UUIDs del servicio BLE propio. El iPhone es periférico (notifica por TX y
/// recibe por RX); el Mac es central (escanea, se suscribe a TX y escribe en RX).
enum BleUUIDs {
    static var service: CBUUID { CBUUID(string: "6A2F0000-1000-4A57-9E3D-5C0FFEE12345") }
    static var tx: CBUUID { CBUUID(string: "6A2F0001-1000-4A57-9E3D-5C0FFEE12345") } // iPhone -> Mac (notify)
    static var rx: CBUUID { CBUUID(string: "6A2F0002-1000-4A57-9E3D-5C0FFEE12345") } // Mac -> iPhone (write)
}

/// Acumula chunks BLE y extrae frames completos (longitud UInt32 + payload),
/// el mismo framing que usa el transporte TCP.
final class FrameReassembler: @unchecked Sendable {
    private var buffer = Data()
    private let lock = NSLock()

    func append(_ data: Data) -> [WireMessage] {
        lock.lock()
        defer { lock.unlock() }
        buffer.append(data)
        var messages: [WireMessage] = []
        while buffer.count >= 4 {
            let length = buffer.withUnsafeBytes { $0.load(as: UInt32.self).bigEndian }
            guard length > 0, length < 10_000_000 else {
                buffer.removeAll()
                break
            }
            guard buffer.count >= 4 + Int(length) else { break }
            // Índices desde startIndex: tras removeSubrange puede no ser 0.
            let frameStart = buffer.startIndex
            let payloadStart = buffer.index(frameStart, offsetBy: 4)
            let payloadEnd = buffer.index(frameStart, offsetBy: 4 + Int(length))
            let payload = Data(buffer[payloadStart..<payloadEnd])
            buffer.removeSubrange(frameStart..<payloadEnd)
            if let msg = try? JSONDecoder().decode(WireMessage.self, from: payload) {
                messages.append(msg)
            }
        }
        return messages
    }
}

func chunked(_ data: Data, maxChunk: Int) -> [Data] {
    guard maxChunk > 0, !data.isEmpty else { return data.isEmpty ? [] : [data] }
    return stride(from: 0, to: data.count, by: maxChunk).map { offset in
        let start = data.index(data.startIndex, offsetBy: offset)
        let end = data.index(data.startIndex, offsetBy: min(offset + maxChunk, data.count))
        return Data(data[start..<end])
    }
}

// MARK: - iPhone (periférico)

public final class PhoneBlePeripheral: NSObject, CBPeripheralManagerDelegate, @unchecked Sendable {
    // @Sendable: estas closures se ejecutan en la cola del delegado BLE, no en el MainActor.
    public var onChunkReceived: (@Sendable (Data) -> Void)?
    public var onSubscriptionChange: (@Sendable (Bool) -> Void)?

    private var manager: CBPeripheralManager?
    private var txCharacteristic: CBMutableCharacteristic?
    private let lock = NSLock()
    private var subscribed = false
    private var started = false
    private var pendingData = Data()
    private var pendingOffset = 0
    private let sendQueue = DispatchQueue(label: "com.sensoresiphone.ble.send")

    public override init() { super.init() }

    public func start() {
        lock.lock()
        guard !started else { lock.unlock(); return }
        started = true
        lock.unlock()
        manager = CBPeripheralManager(delegate: self, queue: DispatchQueue(label: "com.sensoresiphone.ble.peripheral"))
    }

    public var isSubscribed: Bool {
        lock.lock(); defer { lock.unlock() }
        return subscribed
    }

    public func sendData(_ data: Data) {
        // Todo el buffer se manipula en sendQueue: el hilo llamante (p. ej. el
        // gesto del trackpad en el main) solo encola, nunca espera locks ni
        // copia el buffer. Avanzar con offset evita el removeFirst cuadrático.
        sendQueue.async { [weak self] in
            guard let self else { return }
            if self.pendingOffset >= self.pendingData.count {
                self.pendingData.removeAll()
                self.pendingOffset = 0
            }
            self.pendingData.append(data)
            if self.pendingData.count - self.pendingOffset > 1_000_000 {
                self.pendingData.removeAll()
                self.pendingOffset = 0
            }
            self.flushPending()
        }
    }

    private func flushPending() {
        // Solo se llama desde sendQueue.
        while pendingOffset < pendingData.count {
            guard isSubscribed, let manager, let tx = txCharacteristic else { return }
            // 180 bytes: chunk seguro para el MTU negociado habitual (>=185).
            // Ojo: tras removeFirst el startIndex de Data puede no ser 0;
            // acceder siempre con índices derivados de startIndex.
            let end = min(pendingOffset + 180, pendingData.count)
            let startIndex = pendingData.index(pendingData.startIndex, offsetBy: pendingOffset)
            let endIndex = pendingData.index(pendingData.startIndex, offsetBy: end)
            let chunk = Data(pendingData[startIndex..<endIndex])
            if !manager.updateValue(chunk, for: tx, onSubscribedCentrals: nil) {
                // Sin espacio en la cola BLE: esperar a
                // peripheralManagerIsReady(toUpdateSubscribers:) (no inundar).
                return
            }
            pendingOffset = end
            if pendingOffset >= pendingData.count {
                pendingData.removeAll()
                pendingOffset = 0
            } else if pendingOffset > 65_536 {
                pendingData.removeFirst(pendingOffset)
                pendingOffset = 0
            }
        }
    }

    public func peripheralManagerIsReady(toUpdateSubscribers manager: CBPeripheralManager) {
        sendQueue.async { [weak self] in self?.flushPending() }
    }

    public func peripheralManagerDidUpdateState(_ manager: CBPeripheralManager) {
        guard manager.state == .poweredOn else { return }
        let tx = CBMutableCharacteristic(
            type: BleUUIDs.tx,
            properties: [.notify, .read],
            value: nil,
            permissions: [.readable]
        )
        let rx = CBMutableCharacteristic(
            type: BleUUIDs.rx,
            properties: [.write, .writeWithoutResponse],
            value: nil,
            permissions: [.writeable]
        )
        let service = CBMutableService(type: BleUUIDs.service, primary: true)
        service.characteristics = [tx, rx]
        txCharacteristic = tx
        manager.add(service)
    }

    public func peripheralManager(_ manager: CBPeripheralManager, didAdd service: CBService, error: Error?) {
        guard error == nil else { return }
        manager.startAdvertising([
            CBAdvertisementDataServiceUUIDsKey: [BleUUIDs.service],
            CBAdvertisementDataLocalNameKey: "Sensores iPhone",
        ])
    }

    public func peripheralManager(_ manager: CBPeripheralManager, central: CBCentral, didSubscribeTo characteristic: CBCharacteristic) {
        lock.lock(); subscribed = true; lock.unlock()
        onSubscriptionChange?(true)
        sendQueue.async { [weak self] in self?.flushPending() }
    }

    public func peripheralManager(_ manager: CBPeripheralManager, central: CBCentral, didUnsubscribeFrom characteristic: CBCharacteristic) {
        lock.lock(); subscribed = false; lock.unlock()
        onSubscriptionChange?(false)
    }

    public func peripheralManager(_ manager: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
        for request in requests {
            if let value = request.value { onChunkReceived?(value) }
            manager.respond(to: request, withResult: .success)
        }
    }
}

// MARK: - Mac (central)

public final class MacBleCentral: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate, @unchecked Sendable {
    // @Sendable: se ejecutan en la cola del delegado BLE, no en el MainActor.
    public var onChunkReceived: (@Sendable (Data) -> Void)?
    public var onReady: (@Sendable () -> Void)?
    public var onDisconnected: (@Sendable () -> Void)?
    /// Se llama con cada teléfono detectado al escanear (id, nombre, RSSI).
    public var onDiscovered: (@Sendable (UUID, String, Int) -> Void)?
    /// Se llama cuando cambie el estado del Bluetooth de este Mac.
    public var onStateChange: (@Sendable (CBManagerState) -> Void)?

    /// Si está fijado, solo se conecta a ese teléfono (el seleccionado en
    /// Configuración). El identificador es el de este Mac, por eso se guarda aquí.
    public var selectedPeripheralID: UUID?

    private var manager: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var discoveredPeripherals: [UUID: CBPeripheral] = [:]
    private var rxCharacteristic: CBCharacteristic?
    private let lock = NSLock()
    private var wantScan = false
    private var ready = false
    private var pendingData = Data()
    private var pendingOffset = 0
    private let sendQueue = DispatchQueue(label: "com.sensoresiphone.ble.central.send")

    public override init() { super.init() }

    public func startScanning() {
        lock.lock()
        wantScan = true
        let central = manager
        lock.unlock()
        if central == nil {
            manager = CBCentralManager(delegate: self, queue: DispatchQueue(label: "com.sensoresiphone.ble.central"))
        } else if central?.state == .poweredOn {
            scan()
        }
    }

    public func stop() {
        lock.lock()
        wantScan = false
        ready = false
        let periph = peripheral
        let central = manager
        lock.unlock()
        if let periph, let central, periph.state == .connected {
            central.cancelPeripheralConnection(periph)
        }
        central?.stopScan()
        lock.lock()
        peripheral = nil
        rxCharacteristic = nil
        lock.unlock()
    }

    public var isReady: Bool {
        lock.lock(); defer { lock.unlock() }
        return ready
    }

    public func sendData(_ data: Data) {
        // Buffer solo en sendQueue (offset en vez de removeFirst cuadrático);
        // el llamante no espera locks.
        sendQueue.async { [weak self] in
            guard let self else { return }
            if self.pendingOffset >= self.pendingData.count {
                self.pendingData.removeAll()
                self.pendingOffset = 0
            }
            self.pendingData.append(data)
            if self.pendingData.count - self.pendingOffset > 256_000 {
                self.pendingData.removeAll()
                self.pendingOffset = 0
            }
            self.flushPending()
        }
    }

    private func flushPending() {
        // Solo se llama desde sendQueue.
        while pendingOffset < pendingData.count {
            lock.lock()
            let periph = peripheral
            let rx = rxCharacteristic
            let isReady = ready
            lock.unlock()
            guard isReady, let periph, let rx else { return }
            // Respetar el control de flujo: escribir sin respuesta con la
            // cola llena inunda el enlace y puede bloquear al proceso.
            guard periph.canSendWriteWithoutResponse else { return }
            let mtu = periph.maximumWriteValueLength(for: .withoutResponse)
            let chunkSize = mtu > 0 ? mtu : 180
            let end = min(pendingOffset + chunkSize, pendingData.count)
            // Índices desde startIndex: tras removeFirst puede no ser 0.
            let startIndex = pendingData.index(pendingData.startIndex, offsetBy: pendingOffset)
            let endIndex = pendingData.index(pendingData.startIndex, offsetBy: end)
            let chunk = Data(pendingData[startIndex..<endIndex])
            periph.writeValue(chunk, for: rx, type: .withoutResponse)
            pendingOffset = end
            if pendingOffset >= pendingData.count {
                pendingData.removeAll()
                pendingOffset = 0
            } else if pendingOffset > 65_536 {
                pendingData.removeFirst(pendingOffset)
                pendingOffset = 0
            }
        }
    }

    public func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        sendQueue.async { [weak self] in self?.flushPending() }
    }

    private func scan() {
        manager?.scanForPeripherals(withServices: [BleUUIDs.service], options: nil)
    }

    public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        onStateChange?(central.state)
        lock.lock(); let scanning = wantScan; lock.unlock()
        if central.state == .poweredOn && scanning { scan() }
    }

    /// Conecta al teléfono con ese identificador (el elegido en Configuración),
    /// cortando antes la conexión con cualquier otro teléfono.
    public func connect(to identifier: UUID) {
        lock.lock()
        selectedPeripheralID = identifier
        let current = peripheral
        let target = discoveredPeripherals[identifier]
        let mgr = manager
        lock.unlock()

        guard let mgr else {
            // Sin CBCentralManager todavía: crearlo (pide permiso si falta) y
            // escanear; al descubrir el teléfono seleccionado se conecta solo.
            startScanning()
            return
        }
        guard let target else {
            // Este teléfono aún no lo ha descubierto ESTA instancia (p. ej.
            // la lista visible venía de un central anterior ya descartado):
            // escanear hasta encontrarlo en vez de volver en silencio.
            lock.lock(); wantScan = true; lock.unlock()
            if mgr.state == .poweredOn { scan() }
            return
        }
        if let current, current.identifier == identifier {
            if current.state == .connecting {
                // Conexión atascada: cancelar y reintentar (didDisconnect
                // vuelve a llamar a connect(to:) para el seleccionado).
                mgr.cancelPeripheralConnection(current)
            }
            return
        }
        if let current, current.state != .disconnected {
            mgr.cancelPeripheralConnection(current)
        }
        lock.lock()
        peripheral = target
        rxCharacteristic = nil
        ready = false
        lock.unlock()
        mgr.stopScan()
        target.delegate = self
        mgr.connect(target, options: nil)
    }

    public func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        lock.lock()
        discoveredPeripherals[peripheral.identifier] = peripheral
        let currentID = self.peripheral?.identifier
        let selected = selectedPeripheralID
        lock.unlock()
        let advName = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        onDiscovered?(peripheral.identifier, advName ?? peripheral.name ?? "Sensores iPhone", RSSI.intValue)
        // Con teléfono seleccionado solo se conecta a él; sin selección se
        // conecta al primero detectado (como hasta ahora).
        let shouldConnect: Bool
        if let selected {
            shouldConnect = peripheral.identifier == selected && currentID != selected
        } else {
            shouldConnect = currentID == nil
        }
        guard shouldConnect else { return }
        lock.lock()
        self.peripheral = peripheral
        lock.unlock()
        central.stopScan()
        peripheral.delegate = self
        central.connect(peripheral, options: nil)
    }

    public func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        peripheral.discoverServices([BleUUIDs.service])
    }

    public func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        lock.lock()
        let isCurrent = self.peripheral?.identifier == peripheral.identifier
        if isCurrent { self.peripheral = nil }
        let scanning = wantScan
        lock.unlock()
        if isCurrent, scanning { scan() }
    }

    public func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        lock.lock()
        // Solo limpiar el estado si el que se desconecta es el teléfono
        // actual. Al cambiar de teléfono cancelamos el anterior DESPUÉS de
        // fijar el nuevo como actual: sin esta guarda, el didDisconnect del
        // viejo borraba la conexión nueva y el botón Conectar parecía no
        // hacer nada (parpadeo y vuelta a escanear).
        let isCurrent = self.peripheral?.identifier == peripheral.identifier
        if isCurrent {
            self.peripheral = nil
            rxCharacteristic = nil
            ready = false
        }
        let scanning = wantScan
        let selected = selectedPeripheralID
        lock.unlock()
        guard isCurrent else { return }
        sendQueue.async { [weak self] in
            self?.pendingData.removeAll()
            self?.pendingOffset = 0
        }
        onDisconnected?()
        if scanning {
            scan()
            // Si el usuario había pedido este teléfono concreto, reintentar
            // la conexión en vez de quedarse solo escaneando.
            if selected == peripheral.identifier {
                connect(to: peripheral.identifier)
            }
        }
    }

    public func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let service = peripheral.services?.first(where: { $0.uuid == BleUUIDs.service }) else { return }
        peripheral.discoverCharacteristics([BleUUIDs.tx, BleUUIDs.rx], for: service)
    }

    public func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard service.uuid == BleUUIDs.service else { return }
        for characteristic in service.characteristics ?? [] {
            if characteristic.uuid == BleUUIDs.tx {
                peripheral.setNotifyValue(true, for: characteristic)
            } else if characteristic.uuid == BleUUIDs.rx {
                lock.lock(); rxCharacteristic = characteristic; lock.unlock()
            }
        }
    }

    public func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard characteristic.uuid == BleUUIDs.tx, characteristic.isNotifying else { return }
        lock.lock(); ready = true; lock.unlock()
        onReady?()
    }

    public func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard characteristic.uuid == BleUUIDs.tx, let value = characteristic.value else { return }
        onChunkReceived?(value)
    }
}

// MARK: - Túnel USB vía usbmuxd (sin Compartir Internet)

/// Túnel TCP-sobre-USB hacia un puerto del iPhone usando el demonio del
/// sistema usbmuxd (`/var/run/usbmuxd`), el mismo mecanismo que iproxy/Xcode:
/// no requiere hotspot ni interfaz 172.20.10.x, solo el cable USB y que la
/// app iOS esté escuchando en su puerto.
public final class UsbmuxTunnel: @unchecked Sendable {
    public var onData: (@Sendable (Data) -> Void)?
    public var onClose: (@Sendable () -> Void)?

    private let fd: Int32
    private let sendQueue = DispatchQueue(label: "com.sensoresiphone.usbmux.send")
    private let stateLock = NSLock()
    private var closed = false

    private init(fd: Int32) {
        self.fd = fd
    }

    public func startReading() {
        DispatchQueue.global(qos: .default).async { [weak self] in
            guard let self else { return }
            while true {
                var header = Data(count: 4)
                guard Self.readExact(fd, into: &header) else { break }
                // El framing de la app es big-endian (no confundir con la
                // cabecera little-endian del protocolo usbmuxd, ya consumida).
                let length = header.withUnsafeBytes { $0.load(as: UInt32.self).bigEndian }
                guard length > 0, length < 10_000_000 else { break }
                var payload = Data(count: Int(length))
                guard Self.readExact(fd, into: &payload) else { break }
                // Entregar cabecera + payload: el FrameReassembler del
                // receptor espera el stream con prefijos de longitud.
                onData?(header + payload)
            }
            close()
        }
    }

    public func send(_ data: Data) {
        sendQueue.async { [weak self] in
            guard let self else { return }
            data.withUnsafeBytes { ptr in
                guard let base = ptr.baseAddress else { return }
                var sent = 0
                while sent < data.count {
                    let n = Darwin.send(fd, base.advanced(by: sent), data.count - sent, 0)
                    if n < 0 {
                        if errno == EINTR { continue }
                        break
                    }
                    sent += n
                }
            }
        }
    }

    public func close() {
        stateLock.lock()
        if closed {
            stateLock.unlock()
            return
        }
        closed = true
        stateLock.unlock()
        shutdown(fd, SHUT_RDWR)
        Darwin.close(fd)
        onClose?()
    }

    // MARK: Protocolo usbmuxd (plist binario, cabecera LE de 16 bytes)

    private static func readExact(_ fd: Int32, into data: inout Data) -> Bool {
        var offset = 0
        let total = data.count
        while offset < total {
            let n = data.withUnsafeMutableBytes { ptr -> Int in
                guard let base = ptr.baseAddress else { return -1 }
                return Darwin.recv(fd, base.advanced(by: offset), total - offset, 0)
            }
            if n < 0 {
                if errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK { continue }
                return false
            }
            if n == 0 { return false }
            offset += n
        }
        return true
    }

    private static func writeAll(_ fd: Int32, _ data: Data) -> Bool {
        var sent = 0
        while sent < data.count {
            let n = data.withUnsafeBytes { ptr -> Int in
                guard let base = ptr.baseAddress else { return -1 }
                return Darwin.send(fd, base.advanced(by: sent), data.count - sent, 0)
            }
            if n < 0 {
                if errno == EINTR { continue }
                return false
            }
            sent += n
        }
        return true
    }

    private static func sendPlist(fd: Int32, dict: [String: Any], tag: UInt32) -> Bool {
        guard let payload = try? PropertyListSerialization.data(fromPropertyList: dict, format: .binary, options: 0) else { return false }
        var header = Data(count: 16)
        header.withUnsafeMutableBytes { ptr in
            ptr.storeBytes(of: UInt32(payload.count + 16).littleEndian, toByteOffset: 0, as: UInt32.self)
            ptr.storeBytes(of: UInt32(1).littleEndian, toByteOffset: 4, as: UInt32.self)
            ptr.storeBytes(of: UInt32(8).littleEndian, toByteOffset: 8, as: UInt32.self)
            ptr.storeBytes(of: tag.littleEndian, toByteOffset: 12, as: UInt32.self)
        }
        return writeAll(fd, header) && writeAll(fd, payload)
    }

    private static func readPlist(fd: Int32) -> [String: Any]? {
        var header = Data(count: 16)
        guard readExact(fd, into: &header) else { return nil }
        let length = header.withUnsafeBytes { $0.load(as: UInt32.self).littleEndian }
        guard length >= 16, length < 4_000_000 else { return nil }
        var payload = Data(count: Int(length) - 16)
        guard readExact(fd, into: &payload) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: payload, options: [], format: nil)) as? [String: Any]
    }

    private static func openUsbmuxSocket() -> Int32? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let path = "/var/run/usbmuxd"
        _ = path.withCString { src in
            withUnsafeMutablePointer(to: &addr.sun_path) { dst in
                dst.withMemoryRebound(to: CChar.self, capacity: 104) { $0.initialize(from: src, count: strlen(src) + 1) }
            }
        }
        let len = socklen_t(MemoryLayout<sockaddr_un>.size)
        let result = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, len) }
        }
        if result != 0 {
            Darwin.close(fd)
            return nil
        }
        return fd
    }

    public enum ConnectError: Error {
        case noSocket
        case noDevice
        case refused(Int)
        case protocolFailure
    }

    /// Bloqueante: busca el primer dispositivo USB y abre el túnel hacia el
    /// puerto del iPhone. Debe llamarse fuera del hilo principal.
    public static func connectUSB(port: UInt16) -> Result<UsbmuxTunnel, ConnectError> {
        guard let listFd = openUsbmuxSocket() else { return .failure(.noSocket) }
        defer { Darwin.close(listFd) }
        guard sendPlist(fd: listFd, dict: [
            "MessageType": "ListDevices",
            "ProgName": "Sensores iPhone Mac",
            "ClientVersionString": "1.0",
        ], tag: 1) else { return .failure(.protocolFailure) }
        guard let response = readPlist(fd: listFd),
              let devices = response["DeviceList"] as? [[String: Any]] else { return .failure(.protocolFailure) }
        var deviceID: Int?
        for device in devices {
            let properties = device["Properties"] as? [String: Any]
            if (properties?["ConnectionType"] as? String) == "USB",
               let id = (properties?["DeviceID"] as? NSNumber)?.intValue {
                deviceID = id
                break
            }
        }
        guard let deviceID else { return .failure(.noDevice) }

        guard let fd = openUsbmuxSocket() else { return .failure(.noSocket) }
        guard sendPlist(fd: fd, dict: [
            "MessageType": "Connect",
            "DeviceID": deviceID,
            "PortNumber": NSNumber(value: UInt16(bigEndian: port)),
            "ProgName": "Sensores iPhone Mac",
            "ClientVersionString": "1.0",
        ], tag: 2) else {
            Darwin.close(fd)
            return .failure(.protocolFailure)
        }
        guard let result = readPlist(fd: fd) else {
            Darwin.close(fd)
            return .failure(.protocolFailure)
        }
        let code = (result["Number"] as? NSNumber)?.intValue ?? -1
        guard code == 0 else {
            Darwin.close(fd)
            return .failure(.refused(code))
        }
        // Sin timeouts en el socket del túnel: el de 5 s era para el
        // handshake y cortaría la conexión en cuanto hubiera idle.
        var zero = timeval(tv_sec: 0, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &zero, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &zero, socklen_t(MemoryLayout<timeval>.size))
        return .success(UsbmuxTunnel(fd: fd))
    }
}
