//
//  DeviceCommand.swift
//  SensoresCore
//

/// Comandos que el Mac puede enviar al iPhone (periféricos).
public enum DeviceCommand {
    case startSensor(String)   // p. ej. "accelerometer"
    case stopSensor(String)
    case playAudio(url: String)
    case stopAudio
    case requestMicAudio
    case requestCameraFrame
}
