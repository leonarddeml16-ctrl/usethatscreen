import UIKit

/// Keeps the iPad awake while the app is open and dims it while no computer is streaming.
///
/// The iPad is a monitor that waits for the PC, so it must not lock itself, but it should not
/// light up the room either. Brightness goes back to the saved value as soon as a stream
/// starts, a pairing code needs reading, or the app leaves the foreground.
@MainActor
final class ScreenPower {
    private var savedBrightness: CGFloat?

    func setKeepAwake(_ keepAwake: Bool) {
        UIApplication.shared.isIdleTimerDisabled = keepAwake
    }

    func setDimmed(_ dimmed: Bool) {
        guard let screen = Self.screen else { return }
        if dimmed {
            if savedBrightness == nil { savedBrightness = screen.brightness }
            screen.brightness = 0
        } else if let saved = savedBrightness {
            screen.brightness = saved
            savedBrightness = nil
        }
    }

    private static var screen: UIScreen? {
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen }.first
    }
}
