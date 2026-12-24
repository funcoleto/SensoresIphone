import Foundation
import Network

@available(iOS 14.0, macOS 11.0, *)
public final class WifiConnection: DeviceConnection, @unchecked Sendable {
    public private(set) var state: ConnectionState = .disconnected {
        didSet {
            onStateChange?(state)
        }
    }
    
    public var onStateChange: ((ConnectionState) -> Void)?
    public var onCommandReceived: ((DeviceCommand) -> Void)?
    public var onSensorSampleReceived: ((SensorSample) -> Void)?
    
    private var listener: NWListener?
    private var connection: NWConnection?
    private let queue = DispatchQueue(label: "com.sensores.wifi")
    private let isServer: Bool
    private let port: NWEndpoint.Port
    private let host: NWEndpoint.Host?
    
    // Inicializador para Servidor (iPhone)
    public init(port: NWEndpoint.Port = 8080) {
        self.isServer = true
        self.port = port
        self.host = nil
    }
    
    // Inicializador para Cliente (Mac)
    public init(host: String, port: NWEndpoint.Port = 8080) {
        self.isServer = false
        self.host = NWEndpoint.Host(host)
        self.port = port
    }
    
    public func connect() async throws {
        if isServer {
            try startServer()
        } else {
            try startClient()
        }
    }
    
    public func disconnect() {
        state = .disconnected
        listener?.cancel()
        listener = nil
        connection?.cancel()
        connection = nil
    }
    
    public func subscribe(sensorIds: [String]) async {
        // Enviar un comando para indicar al servidor que comience el streaming de estos sensores
        for id in sensorIds {
            try? await send(.startSensor(id))
        }
    }
    
    public func unsubscribe(sensorIds: [String]) {
        for id in sensorIds {
            Task {
                try? await send(.stopSensor(id))
            }
        }
    }
    
    public func send(_ command: DeviceCommand) async throws {
        guard let connection = connection, state == .connected else {
            throw NSError(domain: "WifiConnection", code: -1, userInfo: [NSLocalizedDescriptionKey: "No conectado"])
        }
        
        let data = try JSONEncoder().encode(command)
        // Usamos un prefijo de 4 bytes para el tamaño del mensaje
        var messageData = Data()
        var size = UInt32(data.count).bigEndian
        withUnsafeBytes(of: &size) { messageData.append(contentsOf: $0) }
        messageData.append(data)
        
        return try await withCheckedThrowingContinuation { continuation in
            connection.send(content: messageData, completion: .contentProcessed { error in
                if let error = error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            })
        }
    }
    
    public func sendSample(_ sample: SensorSample) async throws {
        guard let connection = connection, state == .connected else { return }
        let data = try JSONEncoder().encode(sample)
        
        var messageData = Data()
        var size = UInt32(data.count).bigEndian
        withUnsafeBytes(of: &size) { messageData.append(contentsOf: $0) }
        messageData.append(data)
        
        connection.send(content: messageData, completion: .contentProcessed { _ in })
    }
    
    private func startServer() throws {
        let listener = try NWListener(using: .tcp, on: port)
        self.listener = listener
        
        listener.stateUpdateHandler = { [weak self] state in
            guard let self = self else { return }
            switch state {
            case .ready:
                self.state = .connecting // Listo, esperando cliente
            case .failed(let error):
                self.state = .error(error.localizedDescription)
            default:
                break
            }
        }
        
        listener.newConnectionHandler = { [weak self] newConnection in
            guard let self = self else { return }
            self.connection?.cancel()
            self.connection = newConnection
            self.setupConnection(newConnection)
        }
        
        listener.start(queue: queue)
    }
    
    private func startClient() throws {
        guard let host = host else { return }
        let connection = NWConnection(host: host, port: port, using: .tcp)
        self.connection = connection
        setupConnection(connection)
    }
    
    private func setupConnection(_ connection: NWConnection) {
        connection.stateUpdateHandler = { [weak self] state in
            guard let self = self else { return }
            switch state {
            case .ready:
                self.state = .connected
                self.receiveMessage(connection)
            case .failed(let error):
                self.state = .error(error.localizedDescription)
            case .cancelled:
                self.state = .disconnected
            default:
                break
            }
        }
        connection.start(queue: queue)
    }
    
    private func receiveMessage(_ connection: NWConnection) {
        // 1. Leer tamaño de 4 bytes
        connection.receive(minimumIncompleteLength: 4, maximumLength: 4) { [weak self] data, _, isComplete, error in
            guard let self = self else { return }
            if let error = error {
                self.state = .error(error.localizedDescription)
                return
            }
            if isComplete {
                self.state = .disconnected
                return
            }
            guard let data = data, data.count == 4 else {
                self.receiveMessage(connection)
                return
            }
            
            let size = data.withUnsafeBytes { $0.load(as: UInt32.self).bigEndian }
            
            // 2. Leer payload del mensaje completo
            connection.receive(minimumIncompleteLength: Int(size), maximumLength: Int(size)) { data, _, isComplete, error in
                if let error = error {
                    self.state = .error(error.localizedDescription)
                    return
                }
                if let data = data {
                    if self.isServer {
                        // El servidor recibe Comandos
                        if let command = try? JSONDecoder().decode(DeviceCommand.self, from: data) {
                            self.onCommandReceived?(command)
                        }
                    } else {
                        // El cliente recibe Muestras de sensores
                        if let sample = try? JSONDecoder().decode(SensorSample.self, from: data) {
                            self.onSensorSampleReceived?(sample)
                        }
                    }
                }
                
                if !isComplete {
                    self.receiveMessage(connection)
                }
            }
        }
    }
}
