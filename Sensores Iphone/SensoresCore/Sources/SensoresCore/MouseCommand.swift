//
//  MouseCommand.swift
//  SensoresCore
//

/// Botones del mouse sintético que el iPhone envía al Mac.
public enum MouseButton: Int, Codable {
    case left
    case right
    case middle
}

/// Comandos de mouse que el iPhone envía al Mac para implementar el modo trackpad.
public enum MouseCommand: Codable {
    case move(x: Double, y: Double)
    case down(button: MouseButton)
    case up(button: MouseButton)
    case scroll(deltaX: Double, deltaY: Double)
    // Los gestos de pinch/rotate se envían como eventos adicionales (se modelan aparte).
}
