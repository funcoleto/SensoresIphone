import Foundation

public enum MouseButton: String, Codable, Sendable {
    case left
    case right
    case middle
}

public enum MouseCommand: Codable, Sendable, Equatable {
    case move(dx: Double, dy: Double)
    case down(button: MouseButton)
    case up(button: MouseButton)
    case scroll(deltaX: Double, deltaY: Double)
}

public enum DeviceCommand: Codable, Sendable, Equatable {
    case startSensor(String)
    case stopSensor(String)
    case playAudio(url: String)
    case stopAudio
    case requestMicAudio
    case requestCameraFrame
    case mouse(MouseCommand)
}
