import UIKit
import XCTest
import UseThatScreenProtocol
@testable import UseThatScreen

final class KeyboardInputTests: XCTestCase {
    func testModifierFlagsBecomeTheProtocolMask() {
        XCTAssertEqual(KeyboardInput.modifiers([]), 0)
        XCTAssertEqual(KeyboardInput.modifiers([.control, .shift]), 0b0011)
        XCTAssertEqual(KeyboardInput.modifiers([.alternate, .command]), 0b1100)
        XCTAssertEqual(KeyboardInput.modifiers([.alphaShift]), 0)
    }

    func testKeyUsesTheHIDUsageUnchanged() throws {
        let key = try XCTUnwrap(KeyboardInput.key(down: true, usage: 0x04, flags: [.control]))
        XCTAssertEqual(key, Key(action: 1, hidUsage: 0x04, modifiers: 1))
        XCTAssertEqual(KeyboardInput.key(down: false, usage: 0x04, flags: [])?.action, 0)
    }

    func testInvalidUsagesAreDropped() {
        XCTAssertNil(KeyboardInput.key(down: true, usage: 0, flags: []))
        XCTAssertNil(KeyboardInput.key(down: true, usage: 0x1_0000, flags: []))
    }

    func testModifierKeysAreRecognised() {
        XCTAssertTrue(KeyboardInput.isModifier(0xE0))
        XCTAssertTrue(KeyboardInput.isModifier(0xE7))
        XCTAssertFalse(KeyboardInput.isModifier(0x04))
        XCTAssertFalse(KeyboardInput.isModifier(0xE8))
    }
}
