import AVFoundation
import SwiftUI
import UIKit
import UseThatScreenProtocol

struct StreamSurface: UIViewRepresentable {
    let session: DisplaySession
    let config: Config
    let inputEnabled: Bool
    let pencilOnly: Bool
    let fingerMouse: Bool

    func makeUIView(context: Context) -> View {
        View(session: session)
    }

    func updateUIView(_ view: View, context: Context) {
        view.configure(config, inputEnabled: inputEnabled, pencilOnly: pencilOnly, fingerMouse: fingerMouse)
    }

    static func dismantleUIView(_ view: View, coordinator: ()) {
        view.cancelInput()
    }

    final class View: UIView {
        private let session: DisplaySession
        private var input = TabletInput()
        private var config: Config?
        private var inputEnabled = false
        private var videoRect = CGRect.zero
        private var pencilID: ObjectIdentifier?
        private var lastPencilSample: PenSample?
        private var estimatedPencilIndex: NSNumber?
        /// Keys currently held down on the hardware keyboard, by HID usage.
        private var heldKeys: [UInt16: Key] = [:]
        private var repeatKey: Key?
        private var repeatTimer: Timer?

        init(session: DisplaySession) {
            self.session = session
            super.init(frame: .zero)
            backgroundColor = .black
            isMultipleTouchEnabled = true
            layer.addSublayer(session.renderer.layer)
        }

        required init?(coder: NSCoder) { nil }

        func configure(_ config: Config, inputEnabled: Bool, pencilOnly: Bool, fingerMouse: Bool) {
            if !inputEnabled || self.config != config { cancelInput() }
            self.config = config
            self.inputEnabled = inputEnabled
            if let cancelled = input.setPencilOnly(pencilOnly) { send(cancelled.frame) }
            let released = input.setFingerMode(fingerMouse ? .mouse : .touch)
            if let touch = released.touch { send(touch.frame) }
            if let mouse = released.mouse { send(mouse.frame) }
            updateVideoRect()
        }

        // MARK: Hardware keyboard

        override var canBecomeFirstResponder: Bool { true }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { becomeFirstResponder() }
        }

        override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            let unhandled = forwardKeys(presses, down: true)
            if !unhandled.isEmpty { super.pressesBegan(unhandled, with: event) }
        }

        override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            let unhandled = forwardKeys(presses, down: false)
            if !unhandled.isEmpty { super.pressesEnded(unhandled, with: event) }
        }

        override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            let unhandled = forwardKeys(presses, down: false)
            if !unhandled.isEmpty { super.pressesCancelled(unhandled, with: event) }
        }

        /// Sends the key presses to the computer and returns the ones that are not keyboard keys.
        private func forwardKeys(_ presses: Set<UIPress>, down: Bool) -> Set<UIPress> {
            var unhandled = Set<UIPress>()
            for press in presses {
                guard let key = press.key,
                      let message = KeyboardInput.key(down: down, usage: key.keyCode.rawValue,
                                                      flags: key.modifierFlags) else {
                    unhandled.insert(press)
                    continue
                }
                if down {
                    guard inputEnabled else { continue }
                    heldKeys[message.hidUsage] = message
                    send(message.frame)
                    startRepeating(message)
                } else if heldKeys.removeValue(forKey: message.hidUsage) != nil {
                    // Always release what was pressed, even if input has been switched off since.
                    send(message.frame)
                    if repeatKey?.hidUsage == message.hidUsage { stopRepeating() }
                }
            }
            return unhandled
        }

        /// Windows does not repeat a key that was only pressed once, so the repeat is sent from
        /// here: the last key pressed repeats after half a second, about 28 times a second.
        private func startRepeating(_ key: Key) {
            stopRepeating()
            guard !KeyboardInput.isModifier(key.hidUsage) else { return }
            repeatKey = key
            let delay = Timer(timeInterval: 0.5, repeats: false) { [weak self] _ in
                self?.repeatTimer = nil
                self?.beginRepeating()
            }
            RunLoop.main.add(delay, forMode: .common)
            repeatTimer = delay
        }

        private func beginRepeating() {
            guard repeatKey != nil else { return }
            let timer = Timer(timeInterval: 0.035, repeats: true) { [weak self] _ in
                guard let self, self.inputEnabled, let key = self.repeatKey else {
                    self?.stopRepeating()
                    return
                }
                self.send(key.frame)
            }
            RunLoop.main.add(timer, forMode: .common)
            repeatTimer = timer
        }

        private func stopRepeating() {
            repeatTimer?.invalidate()
            repeatTimer = nil
            repeatKey = nil
        }

        private func releaseKeys() {
            stopRepeating()
            for var key in heldKeys.values {
                key.action = 0
                send(key.frame)
            }
            heldKeys.removeAll()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            session.renderer.layer.frame = bounds
            CATransaction.commit()
            updateVideoRect()
        }

        private func updateVideoRect() {
            guard let config, !bounds.isEmpty else { return }
            let rect = AVMakeRect(aspectRatio: CGSize(width: Int(config.width), height: Int(config.height)),
                                  insideRect: bounds)
            if rect != videoRect {
                cancelInput()
                videoRect = rect
            }
        }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            forward(touches, event: event, action: .down)
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
            forward(touches, event: event, action: .move)
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
            forward(touches, event: event, action: .up)
        }

        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
            forward(touches, event: event, action: .cancel)
        }

        override func touchesEstimatedPropertiesUpdated(_ touches: Set<UITouch>) {
            // A corrected sample can update the current point without replaying an earlier stroke segment.
            guard inputEnabled, let index = estimatedPencilIndex,
                  let touch = touches.first(where: { $0.type == .pencil && $0.estimationUpdateIndex == index })
            else { return }
            let sample = pencilSample(touch, action: .move)
            rememberPencil(touch, sample: sample)
            send(Pen(samples: [sample]).frame)
        }

        private func forward(_ touches: Set<UITouch>, event: UIEvent?, action: TabletInput.Action) {
            guard inputEnabled, !videoRect.isEmpty else { return }
            // Suppress simultaneous palm contacts before sending the Pencil's down event.
            for touch in touches where touch.type == .pencil {
                forwardPencil(touch, event: event, action: action)
            }
            let fingers: [(AnyObject, CGPoint)] = touches.filter { $0.type == .direct }.map {
                ($0, $0.location(in: self))
            }
            if !fingers.isEmpty, let snapshot = input.fingers(fingers, action: action, in: videoRect) {
                send(snapshot.frame)
            }
            if !fingers.isEmpty {
                for message in input.mouse(fingers, action: action, in: videoRect) { send(message.frame) }
            }
        }

        private func forwardPencil(_ touch: UITouch, event: UIEvent?, action: TabletInput.Action) {
            let id = ObjectIdentifier(touch)
            if action == .down {
                guard pencilID == nil, videoRect.contains(touch.preciseLocation(in: self)) else { return }
                pencilID = id
                if let cancelled = input.setPencilDown(true) { send(cancelled.frame) }
                if let mouseUp = input.releaseMouse() { send(mouseUp.frame) }
            } else {
                guard pencilID == id else { return }
            }

            let coalesced = action == .move ? event?.coalescedTouches(for: touch) : nil
            let points = coalesced.flatMap { $0.isEmpty ? nil : $0 } ?? [touch]
            var samples = points.suffix(Int(UInt8.max)).map { pencilSample($0, action: action) }
            if action == .up || action == .cancel {
                if action == .up, var exit = samples.last {
                    exit.action = 5 // Hover exit closes host tablet proximity after contact.
                    samples.append(exit)
                }
                clearPencil()
            } else if let latest = points.last, let sample = samples.last {
                rememberPencil(latest, sample: sample)
            }
            send(Pen(samples: samples).frame)
        }

        private func pencilSample(_ touch: UITouch, action: TabletInput.Action) -> PenSample {
            TabletInput.pencil(action: action, at: touch.preciseLocation(in: self), in: videoRect,
                               force: touch.force, maximumForce: touch.maximumPossibleForce,
                               altitude: touch.altitudeAngle, azimuth: touch.azimuthUnitVector(in: self),
                               timestamp: touch.timestamp)
        }

        private func rememberPencil(_ touch: UITouch, sample: PenSample) {
            lastPencilSample = sample
            estimatedPencilIndex = touch.estimatedPropertiesExpectingUpdates.isEmpty ? nil : touch.estimationUpdateIndex
        }

        private func clearPencil() {
            pencilID = nil
            lastPencilSample = nil
            estimatedPencilIndex = nil
            _ = input.setPencilDown(false)
        }

        func cancelInput() {
            releaseKeys()
            if let cancelled = input.cancelFingers() { send(cancelled.frame) }
            if let mouseUp = input.releaseMouse() { send(mouseUp.frame) }
            if var sample = lastPencilSample {
                sample.action = 6
                sample.pressure = 0
                send(Pen(samples: [sample]).frame)
            }
            clearPencil()
        }

        private func send(_ frame: Frame) {
            guard let config else { return }
            session.sendInput(frame, streamID: config.streamID)
        }
    }
}
