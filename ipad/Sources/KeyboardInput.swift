import UIKit
import UseThatScreenProtocol

/// Hardware keyboard events in the shape the protocol expects (`KEY`, PROTOCOL.md 5.5).
enum KeyboardInput {
    static let ctrl: UInt16 = 1 << 0
    static let shift: UInt16 = 1 << 1
    static let alt: UInt16 = 1 << 2
    static let meta: UInt16 = 1 << 3

    /// The modifiers held for a key, as the protocol bit mask.
    static func modifiers(_ flags: UIKeyModifierFlags) -> UInt16 {
        var mask: UInt16 = 0
        if flags.contains(.control) { mask |= ctrl }
        if flags.contains(.shift) { mask |= shift }
        if flags.contains(.alternate) { mask |= alt }
        if flags.contains(.command) { mask |= meta }
        return mask
    }

    /// `usage` is a USB HID keyboard-page usage, which is what `UIKeyboardHIDUsage` holds.
    static func key(down: Bool, usage: Int, flags: UIKeyModifierFlags) -> Key? {
        guard usage > 0, usage <= Int(UInt16.max) else { return nil }
        return Key(action: down ? 1 : 0, hidUsage: UInt16(usage), modifiers: modifiers(flags))
    }

    /// Left and right Ctrl, Shift, Alt and Windows keys.
    static func isModifier(_ usage: UInt16) -> Bool {
        (0xE0...0xE7).contains(usage)
    }
}
