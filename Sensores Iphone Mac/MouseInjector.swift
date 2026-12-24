import Foundation
import CoreGraphics
import SensoresCore

public final class MouseInjector {
    public init() {}
    
    public func inject(_ command: MouseCommand) {
        switch command {
        case .move(let dx, let dy):
            let currentLocation = CGEvent(source: nil)?.location ?? .zero
            let newLocation = CGPoint(x: currentLocation.x + CGFloat(dx), y: currentLocation.y + CGFloat(dy))
            
            let moveEvent = CGEvent(
                mouseEventSource: nil,
                mouseType: .mouseMoved,
                mouseCursorPosition: newLocation,
                mouseButton: .left
            )
            moveEvent?.post(tap: .cghidEventTap)
            
        case .down(let button):
            let currentLocation = CGEvent(source: nil)?.location ?? .zero
            let type: CGEventType
            let cgButton: CGMouseButton
            
            switch button {
            case .left:
                type = .leftMouseDown
                cgButton = .left
            case .right:
                type = .rightMouseDown
                cgButton = .right
            case .middle:
                type = .otherMouseDown
                cgButton = .center
            }
            
            let event = CGEvent(
                mouseEventSource: nil,
                mouseType: type,
                mouseCursorPosition: currentLocation,
                mouseButton: cgButton
            )
            event?.post(tap: .cghidEventTap)
            
        case .up(let button):
            let currentLocation = CGEvent(source: nil)?.location ?? .zero
            let type: CGEventType
            let cgButton: CGMouseButton
            
            switch button {
            case .left:
                type = .leftMouseUp
                cgButton = .left
            case .right:
                type = .rightMouseUp
                cgButton = .right
            case .middle:
                type = .otherMouseUp
                cgButton = .center
            }
            
            let event = CGEvent(
                mouseEventSource: nil,
                mouseType: type,
                mouseCursorPosition: currentLocation,
                mouseButton: cgButton
            )
            event?.post(tap: .cghidEventTap)
            
        case .scroll(let deltaX, let deltaY):
            // Crear evento de rueda de desplazamiento
            let event = CGEvent(
                scrollWheelEvent2Source: nil,
                units: .pixel,
                wheelCount: 2,
                wheel1: Int32(deltaY),
                wheel2: Int32(deltaX),
                wheel3: 0
            )
            event?.post(tap: .cghidEventTap)
        }
    }
}
