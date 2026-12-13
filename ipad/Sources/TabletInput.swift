import CoreGraphics
import Foundation
import UseThatScreenProtocol

struct TabletInput {
    enum Action: UInt8 {
        case down, move, up, cancel
    }

    static let maxTouches: UInt8 = 10
    static let pencilCapabilities: UInt32 = 0b11 // Pressure and tilt

    /// What a finger on the screen means on the computer.
    enum FingerMode: String {
        /// Real touch contacts: scrolling, pinching and the touch keyboard behave as on a tablet.
        case touch
        /// One finger acts as the left mouse button: tap to click, drag to drag.
        case mouse
    }

    private var contacts: [ObjectIdentifier: TouchContact] = [:]
    private var pencilDown = false
    private var pencilOnly = false
    private var fingerMode = FingerMode.touch
    private var mouseFinger: ObjectIdentifier?
    private var mousePosition: (x: UInt16, y: UInt16)?

    mutating func fingers(_ changes: [(AnyObject, CGPoint)], action: Action, in rect: CGRect) -> Touch? {
        guard fingerMode == .touch, !pencilDown, !pencilOnly, !rect.isEmpty else { return nil }
        if action == .cancel { return cancelFingers() }

        var released: [ObjectIdentifier] = []
        var changed = false
        for (touch, position) in changes {
            let key = ObjectIdentifier(touch)
            let id: UInt8
            if action == .down {
                guard contacts[key] == nil, rect.contains(position),
                      let freeID = (0..<Self.maxTouches).first(where: { id in
                          !contacts.values.contains(where: { $0.id == id })
                      }) else { continue }
                id = freeID
            } else {
                guard let contact = contacts[key] else { continue }
                id = contact.id
            }
            let (x, y) = Self.coordinates(position, in: rect)
            contacts[key] = TouchContact(id: id, action: action.rawValue, x: x, y: y,
                                         pressure: action == .up ? 0 : .max, size: 0)
            changed = true
            if action == .up { released.append(key) }
        }
        guard changed else { return nil }
        let snapshot = Touch(contacts: contacts.values.sorted { $0.id < $1.id })
        for key in released { contacts.removeValue(forKey: key) }
        for key in Array(contacts.keys) { contacts[key]?.action = Action.move.rawValue }
        return snapshot
    }

    /// Mouse messages for finger changes while the finger mode is `.mouse`. The first finger down
    /// is the mouse; further fingers are ignored until it lifts.
    mutating func mouse(_ changes: [(AnyObject, CGPoint)], action: Action, in rect: CGRect) -> [Mouse] {
        guard fingerMode == .mouse, !pencilDown, !pencilOnly, !rect.isEmpty else { return [] }
        if action == .cancel { return releaseMouse().map { [$0] } ?? [] }
        var messages: [Mouse] = []
        for (touch, position) in changes {
            let key = ObjectIdentifier(touch)
            let (x, y) = Self.coordinates(position, in: rect)
            switch action {
            case .down:
                guard mouseFinger == nil, rect.contains(position) else { continue }
                mouseFinger = key
                mousePosition = (x, y)
                messages.append(Mouse(action: 0, button: 0, x: x, y: y))
                messages.append(Mouse(action: 1, button: 0, x: x, y: y))
            case .move:
                guard mouseFinger == key else { continue }
                mousePosition = (x, y)
                messages.append(Mouse(action: 0, button: 0, x: x, y: y))
            case .up:
                guard mouseFinger == key else { continue }
                messages.append(Mouse(action: 0, button: 0, x: x, y: y))
                messages.append(Mouse(action: 2, button: 0, x: x, y: y))
                mouseFinger = nil
                mousePosition = nil
            case .cancel:
                break
            }
        }
        return messages
    }

    /// Lets go of the mouse button if a finger is holding it.
    mutating func releaseMouse() -> Mouse? {
        defer {
            mouseFinger = nil
            mousePosition = nil
        }
        guard mouseFinger != nil, let position = mousePosition else { return nil }
        return Mouse(action: 2, button: 0, x: position.x, y: position.y)
    }

    /// Switches between touch and mouse. Whatever the old mode still holds is released first.
    mutating func setFingerMode(_ mode: FingerMode) -> (touch: Touch?, mouse: Mouse?) {
        guard mode != fingerMode else { return (nil, nil) }
        let released = (touch: cancelFingers(), mouse: releaseMouse())
        fingerMode = mode
        return released
    }

    mutating func setPencilDown(_ down: Bool) -> Touch? {
        pencilDown = down
        return down ? cancelFingers() : nil
    }

    mutating func setPencilOnly(_ enabled: Bool) -> Touch? {
        pencilOnly = enabled
        return enabled ? cancelFingers() : nil
    }

    mutating func cancelFingers() -> Touch? {
        guard !contacts.isEmpty else { return nil }
        let cancelled = contacts.values.sorted { $0.id < $1.id }.map { contact in
            var contact = contact
            contact.action = Action.cancel.rawValue
            contact.pressure = 0
            return contact
        }
        contacts.removeAll()
        return Touch(contacts: cancelled)
    }

    static func pencil(action: Action, at position: CGPoint, in rect: CGRect, force: CGFloat,
                       maximumForce: CGFloat, altitude: CGFloat, azimuth: CGVector,
                       timestamp: TimeInterval) -> PenSample {
        let (x, y) = coordinates(position, in: rect)
        let pressure = maximumForce > 0 && (action == .down || action == .move)
            ? normalized(force / maximumForce) : 0
        // Project the stylus axis onto each vertical plane to get signed tilt from vertical.
        let vertical = sin(altitude)
        let horizontal = cos(altitude)
        let tiltX = atan2(azimuth.dx * horizontal, vertical) * 18000 / .pi
        let tiltY = atan2(azimuth.dy * horizontal, vertical) * 18000 / .pi
        return PenSample(action: action == .cancel ? 6 : action.rawValue, tool: 0, buttons: 0,
                         x: x, y: y, pressure: pressure, tiltX: Int16(tiltX.rounded()),
                         tiltY: Int16(tiltY.rounded()), twist: 0,
                         timeMs: UInt32(truncatingIfNeeded: UInt64(timestamp * 1000)))
    }

    private static func coordinates(_ position: CGPoint, in rect: CGRect) -> (UInt16, UInt16) {
        (normalized((position.x - rect.minX) / rect.width),
         normalized((position.y - rect.minY) / rect.height))
    }

    private static func normalized(_ value: CGFloat) -> UInt16 {
        UInt16((min(max(value, 0), 1) * CGFloat(UInt16.max)).rounded())
    }
}
