//
//  DeviceInfo.swift
//  SensoresCore
//

import Foundation

/// Información general del dispositivo iPhone (nombre, modelo, sensores y periféricos disponibles).
public struct DeviceInfo: Codable {
    public let name: String
    public let model: String
    public let availableSensors: [String]
    public let availablePeripherals: [String] // "speaker", "microphone", "camera"

    public init(name: String, model: String, availableSensors: [String], availablePeripherals: [String]) {
        self.name = name
        self.model = model
        self.availableSensors = availableSensors
        self.availablePeripherals = availablePeripherals
    }
}
