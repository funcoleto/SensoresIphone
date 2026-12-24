//
//  ConnectionState.swift
//  SensoresCore
//

public enum ConnectionState {
    case disconnected
    case connecting
    case connected
    case error(String)
}
