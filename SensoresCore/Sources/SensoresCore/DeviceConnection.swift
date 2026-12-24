import Foundation

public protocol DeviceConnection: AnyObject {
    var state: ConnectionState { get }

    func connect() async throws
    func disconnect()
    func subscribe(sensorIds: [String]) async
    func unsubscribe(sensorIds: [String])
    func send(_ command: DeviceCommand) async throws
}
