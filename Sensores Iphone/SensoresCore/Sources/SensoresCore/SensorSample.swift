//
//  SensorSample.swift
//  SensoresCore
//

import Foundation

/// Una muestra de un sensor, enviada desde el iPhone al Mac.
public struct SensorSample: Codable {
    public let sensorId: String
    public let timestamp: Date
    public let value: SensorValue

    public init(sensorId: String, timestamp: Date, value: SensorValue) {
        self.sensorId = sensorId
        self.timestamp = timestamp
        self.value = value
    }
}

/// Valores que pueden tomar los sensores.
public enum SensorValue: Codable {
    case acceleration(x: Double, y: Double, z: Double)
    case rotation(x: Double, y: Double, z: Double)
    case magneticField(x: Double, y: Double, z: Double)
    case userAcceleration(x: Double, y: Double, z: Double)
    case gravity(x: Double, y: Double, z: Double)
    case attitude(pitch: Double, roll: Double, yaw: Double)
    case barometer(pressure: Double, altitude: Double)
    case pedometer(steps: Int, activity: String)
    case thermalState(level: String)
    case depth(depth: [Float])
    case proximity(isNear: Bool)
    case light(intensity: Double)
    case blendShapes(coefficients: [Double])
    case location(coordinate: Double, altitude: Double)
    case nfc(event: String)
    case audio(frame: [Float])
}
