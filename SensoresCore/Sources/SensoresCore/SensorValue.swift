import Foundation

public enum SensorValue: Codable, Sendable, Equatable {
    case acceleration(x: Double, y: Double, z: Double)
    case rotation(x: Double, y: Double, z: Double)
    case magneticField(x: Double, y: Double, z: Double)
    case userAcceleration(x: Double, y: Double, z: Double)
    case gravity(x: Double, y: Double, z: Double)
    case attitude(pitch: Double, roll: Double, yaw: Double)
    case barometer(pressure: Double, altitude: Double)
    case pedometer(steps: Int, activity: String)
    case thermalState(level: String)
    case depth([Float])
    case proximity(Bool)
    case light(Double)
    case blendShapes([String: Float])
    case location(coordinate: Double, altitude: Double)
    case nfc(String)
    case audio([Float])
}
