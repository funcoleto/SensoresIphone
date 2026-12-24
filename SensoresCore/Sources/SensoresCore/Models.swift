import Foundation

public struct DeviceInfo: Codable, Sendable, Equatable {
    public let name: String
    public let model: String
    public let availableSensors: [String]
    public let availablePeripherals: [String]

    public init(name: String, model: String, availableSensors: [String], availablePeripherals: [String]) {
        self.name = name
        self.model = model
        self.availableSensors = availableSensors
        self.availablePeripherals = availablePeripherals
    }
}

public enum ConnectionState: Sendable, Equatable {
    case disconnected
    case connecting
    case connected
    case error(String)
}

public struct SensorSample: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public let sensorId: String
    public let timestamp: Date
    public let value: SensorValue

    public init(id: UUID = UUID(), sensorId: String, timestamp: Date = Date(), value: SensorValue) {
        self.id = id
        self.sensorId = sensorId
        self.timestamp = timestamp
        self.value = value
    }
}
