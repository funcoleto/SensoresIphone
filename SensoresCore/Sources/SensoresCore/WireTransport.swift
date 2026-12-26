import Foundation
import Network
import Combine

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
    /// Pulsación/soltado real de un modificador (flagsChanged en el Mac).
    case modifierPress(modifier: String, pressed: Bool)
}

private enum WireFraming {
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
    @Published public private(set) var statusText = "Iniciando servidor WiFi..."
    @Published public private(set) var localIPAddress = ""
    public var onMessage: ((WireMessage) -> Void)?

    private var listener: NWListener?
    private var activeConnection: NWConnection?
    private let queue = DispatchQueue(label: "com.sensoresiphone.server")

    public init() {}

    public func start() {
        guard listener == nil else { return }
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
                        self.statusText = "Esperando al Mac (WiFi)"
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

    private func accept(_ connection: NWConnection) {
        activeConnection?.cancel()
        activeConnection = connection

        connection.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch state {
                case .ready:
                    self.isConnected = true
                    self.statusText = "Conectado al Mac"
                    self.startReceiving(on: connection)
                case .failed, .cancelled:
                    self.isConnected = false
                    self.statusText = "Esperando al Mac (WiFi)"
                default:
                    break
                }
            }
        }
        connection.start(queue: queue)
    }

    private func startReceiving(on connection: NWConnection) {
        WireFraming.receiveNextFrame(on: connection, handler: { [weak self] msg in
            Task { @MainActor [weak self] in
                self?.onMessage?(msg)
            }
        }, onError: { [weak self] in
            Task { @MainActor [weak self] in
                self?.isConnected = false
                self?.statusText = "Esperando al Mac (WiFi)"
            }
        })
    }

    public func send(_ message: WireMessage) {
        guard isConnected, let conn = activeConnection, let frame = WireFraming.encode(message) else { return }
        conn.send(content: frame, completion: .contentProcessed { _ in })
    }

    private static func getWiFiAddress() -> String? {
        var address: String?
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }
        for ptr in sequence(first: firstAddr, next: { $0.pointee.ifa_next }) {
            let interface = ptr.pointee
            let addrFamily = interface.ifa_addr.pointee.sa_family
            if addrFamily == UInt8(AF_INET) {
                let name = String(cString: interface.ifa_name)
                if name == "en0" {
                    var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    getnameinfo(interface.ifa_addr, socklen_t(interface.ifa_addr.pointee.sa_len), &hostname, socklen_t(hostname.count), nil, socklen_t(0), NI_NUMERICHOST)
                    address = String(cString: hostname)
                }
            }
        }
        return address
    }
}

@MainActor
public final class MacClientTransport: ObservableObject {
    @Published public private(set) var isConnected = false
    @Published public private(set) var statusText = "Buscando iPhone..."
    @Published public private(set) var discoveredCount = 0
    public var onMessage: ((WireMessage) -> Void)?

    private var browser: NWBrowser?
    private var connection: NWConnection?
    private let queue = DispatchQueue(label: "com.sensoresiphone.client")

    public init() {}

    public func startBrowsing() {
        stop()
        statusText = "Buscando iPhone en WiFi..."
        let params = NWParameters.tcp
        params.includePeerToPeer = true
        let browser = NWBrowser(for: .bonjour(type: WireFraming.serviceType, domain: nil), using: params)

        browser.browseResultsChangedHandler = { [weak self] results, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.discoveredCount = results.count
                if !self.isConnected, let first = results.first {
                    self.connect(to: first.endpoint)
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
        self.browser = browser
    }

    public func connectUSB(port: UInt16 = 50505) {
        connectManual(host: "172.20.10.1", port: port)
        statusText = "Conectando por USB (172.20.10.1)..."
    }

    public func connectManual(host: String, port: UInt16 = 50505) {
        stop()
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let nwPort = NWEndpoint.Port(rawValue: port) else { return }
        connect(to: .hostPort(host: NWEndpoint.Host(trimmed), port: nwPort))
    }

    private func connect(to endpoint: NWEndpoint) {
        connection?.cancel()
        statusText = "Conectando al iPhone..."
        let conn = NWConnection(to: endpoint, using: .tcp)
        self.connection = conn

        conn.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch state {
                case .ready:
                    self.isConnected = true
                    self.statusText = "iPhone conectado"
                    self.startReceiving(on: conn)
                case .failed, .cancelled:
                    self.isConnected = false
                    self.statusText = "Desconectado"
                default:
                    break
                }
            }
        }
        conn.start(queue: queue)
    }

    private func startReceiving(on connection: NWConnection) {
        WireFraming.receiveNextFrame(on: connection, handler: { [weak self] msg in
            Task { @MainActor [weak self] in
                self?.onMessage?(msg)
            }
        }, onError: { [weak self] in
            Task { @MainActor [weak self] in
                self?.isConnected = false
                self?.statusText = "Desconectado"
            }
        })
    }

    public func stop() {
        browser?.cancel()
        browser = nil
        connection?.cancel()
        connection = nil
        isConnected = false
        statusText = "Desconectado"
    }

    public func send(_ message: WireMessage) {
        guard isConnected, let conn = connection, let frame = WireFraming.encode(message) else { return }
        conn.send(content: frame, completion: .contentProcessed { _ in })
    }
}
