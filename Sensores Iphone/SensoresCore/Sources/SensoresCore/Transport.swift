//
//  Transport.swift
//  SensoresCore
//

/// Abstracción de transporte (USB, Bluetooth, WiFi).
public protocol Transport {
    var name: String { get }
}

/// Transporte Bluetooth (BLE): el iPhone actúa de periférico, el Mac de central.
public struct BleTransport: Transport {
    public var name: String { "bluetooth" }
}

/// Transporte WiFi: el iPhone ofrece un servidor local, el Mac se conecta.
public struct WifiTransport: Transport {
    public var name: String { "wifi" }
}

/// Transporte USB (MFi / ExternalAccessory). Fase 2.
public struct UsbTransport: Transport {
    public var name: String { "usb" }
}
