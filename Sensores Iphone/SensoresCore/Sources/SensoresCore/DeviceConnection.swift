//
//  DeviceConnection.swift
//  SensoresCore
//

/// Protocolo que deben implementar los clientes (Mac) y periféricos (iPhone).
public protocol DeviceConnection {
    func connect() async throws
    func disconnect()
    func subscribe(sensorIds: [String]) async
    func unsubscribe(sensorIds: [String])
    func send(_ command: DeviceCommand)
}
