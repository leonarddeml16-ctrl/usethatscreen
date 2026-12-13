import XCTest
import UseThatScreenProtocol
@testable import UseThatScreen

final class TabletInputTests: XCTestCase {
    private let surface = CGRect(x: 0, y: 100, width: 400, height: 200)
    private let first = NSObject()
    private let second = NSObject()

    func testTouchesMustBeginInsideVideoAndKeepTheirIDThroughRelease() throws {
        var input = TabletInput()
        XCTAssertNil(input.fingers([(first, CGPoint(x: 100, y: 50))], action: .down, in: surface))
        XCTAssertNil(input.fingers([(first, CGPoint(x: 100, y: 200))], action: .move, in: surface))
        let down = try XCTUnwrap(input.fingers([(first, CGPoint(x: 100, y: 200))], action: .down, in: surface))
        let up = try XCTUnwrap(input.fingers([(first, CGPoint(x: 450, y: 200))], action: .up, in: surface))
        XCTAssertEqual(down.contacts.map(\.action), [0])
        XCTAssertEqual(down.contacts.first?.x, 16384)
        XCTAssertEqual(down.contacts.first?.y, 32768)
        XCTAssertEqual(up.contacts.first?.id, down.contacts.first?.id)
        XCTAssertEqual(up.contacts.first?.x, 65535)
        XCTAssertEqual(up.contacts.map(\.action), [2])
    }

    func testSecondFingerAndLiftIncludeTheOtherFingerInTheSnapshot() throws {
        var input = TabletInput()
        let point = CGPoint(x: 100, y: 200)
        _ = input.fingers([(first, point)], action: .down, in: surface)
        let two = try XCTUnwrap(input.fingers([(second, point)], action: .down, in: surface))
        XCTAssertEqual(two.contacts.map(\.action), [1, 0])
        XCTAssertNotEqual(two.contacts[0].id, two.contacts[1].id)
        let lift = try XCTUnwrap(input.fingers([(first, point)], action: .up, in: surface))
        XCTAssertEqual(lift.contacts.map(\.action), [2, 1])
    }

    func testPalmSuppressionCancelsHeldFingersAndRequiresFreshTouch() throws {
        var input = TabletInput()
        let point = CGPoint(x: 100, y: 200)
        _ = input.fingers([(first, point)], action: .down, in: surface)
        XCTAssertEqual(input.setPencilDown(true)?.contacts.map(\.action), [3])
        XCTAssertNil(input.fingers([(second, point)], action: .down, in: surface))
        _ = input.setPencilDown(false)
        XCTAssertNil(input.fingers([(first, point)], action: .move, in: surface))
        XCTAssertNotNil(input.fingers([(first, point)], action: .down, in: surface))
        XCTAssertEqual(input.setPencilOnly(true)?.contacts.map(\.action), [3])
        XCTAssertNil(input.fingers([(second, point)], action: .down, in: surface))
    }

    func testPencilPreservesPressureTiltAndTimestampInWireFrame() throws {
        let sample = TabletInput.pencil(action: .move, at: CGPoint(x: 300, y: 150), in: surface,
                                       force: 1, maximumForce: 4, altitude: .pi / 4,
                                       azimuth: CGVector(dx: 0, dy: -1), timestamp: 12.5)
        let pen = try Pen(body: Pen(samples: [sample]).frame.body)
        XCTAssertEqual(pen.samples.first, PenSample(action: 1, tool: 0, buttons: 0,
            x: 49151, y: 16384, pressure: 16384, tiltX: 0, tiltY: -4500, twist: 0, timeMs: 12500))
    }
}

final class FingerMouseTests: XCTestCase {
    private let surface = CGRect(x: 0, y: 100, width: 400, height: 200)
    private let first = NSObject()
    private let second = NSObject()

    func testTouchModeIgnoresMouseAndMouseModeIgnoresTouch() {
        var input = TabletInput()
        XCTAssertTrue(input.mouse([(first, CGPoint(x: 100, y: 200))], action: .down, in: surface).isEmpty)
        _ = input.setFingerMode(.mouse)
        XCTAssertNil(input.fingers([(first, CGPoint(x: 100, y: 200))], action: .down, in: surface))
        XCTAssertFalse(input.mouse([(first, CGPoint(x: 100, y: 200))], action: .down, in: surface).isEmpty)
    }

    func testTapIsMoveThenPressThenRelease() {
        var input = TabletInput()
        _ = input.setFingerMode(.mouse)
        let point = CGPoint(x: 100, y: 200)
        let down = input.mouse([(first, point)], action: .down, in: surface)
        let up = input.mouse([(first, point)], action: .up, in: surface)
        XCTAssertEqual(down.map(\.action), [0, 1])
        XCTAssertEqual(up.map(\.action), [0, 2])
        XCTAssertEqual(down.first?.x, 16384)
        XCTAssertEqual(down.first?.y, 32768)
    }

    func testOnlyTheFirstFingerIsTheMouse() {
        var input = TabletInput()
        _ = input.setFingerMode(.mouse)
        let point = CGPoint(x: 100, y: 200)
        _ = input.mouse([(first, point)], action: .down, in: surface)
        XCTAssertTrue(input.mouse([(second, point)], action: .down, in: surface).isEmpty)
        XCTAssertTrue(input.mouse([(second, point)], action: .up, in: surface).isEmpty)
        XCTAssertEqual(input.mouse([(first, point)], action: .move, in: surface).map(\.action), [0])
    }

    func testSwitchingModeAndPalmReleaseLetGoOfTheButton() throws {
        var input = TabletInput()
        _ = input.setFingerMode(.mouse)
        let point = CGPoint(x: 100, y: 200)
        _ = input.mouse([(first, point)], action: .down, in: surface)
        let release = try XCTUnwrap(input.releaseMouse())
        XCTAssertEqual(release.action, 2)
        XCTAssertNil(input.releaseMouse())
        _ = input.mouse([(first, point)], action: .down, in: surface)
        XCTAssertEqual(input.setFingerMode(.touch).mouse?.action, 2)
    }
}
