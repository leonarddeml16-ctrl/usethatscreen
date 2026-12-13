# Use That Screen for iPad

The iPadOS 17+ client displays a Mac or Windows desktop over the local network.
Choose **Extend** or **Mirror** on the iPad, then select the iPad from the
computer app's **Wi-Fi** list. The first connection asks you to compare six
digits on both devices. Pairing keys are stored in the iPad Keychain.

The iPad sends direct touch and Apple Pencil input over the Wi-Fi session.
On macOS, one finger taps or drags at the corresponding desktop position,
two fingers scroll, and a quick two-finger tap right-clicks. Apple Pencil
pressure and tilt are sent as tablet events. Drawing app compatibility
depends on how the app handles macOS tablet events and needs device reports.
Allow Use That Screen in macOS **Privacy & Security → Accessibility** to send input.

Finger input is paused while the Pencil touches the screen. Turn on
**Pencil Only** in the stream toolbar to disable finger input on the remote
desktop between strokes. The iPad controls still respond to touch.

Shared windows are view-only. The client receives H.264 video. Audio,
keyboard, clipboard and USB are outside this build. Windows requires a
virtual display driver to extend the desktop.

## Build

Install Xcode with the iOS SDK and [XcodeGen](https://github.com/yonaskolb/XcodeGen).
From this directory:

```sh
xcodegen generate
open UseThatScreen.xcodeproj
```

Run the **UseThatScreen** scheme on an iPad simulator, or select your Apple
development team under **Signing & Capabilities** and run it on a connected iPad.
Keep Xcode's simulator signing enabled so the app can use the Keychain. Allow
local-network access when iPadOS asks.

For a simulator video check, keep the app open and run the
[reference host](../tools/usethatscreen_ref.py) against `127.0.0.1:47820` with
Python, `cryptography`, and `ffmpeg` installed.

## Test on a physical iPad

1. Install the iPad app from Xcode and put the iPad and computer on the same Wi-Fi.
2. Select **Mirror** on the iPad. Confirm that the computer lists the iPad under
   **Wi-Fi**, then select it and compare the six-digit code on both devices.
3. Tap and drag a window at its displayed position. On the Mac, also try
   two-finger scrolling and a two-finger tap. Rotate the iPad and repeat.
4. In a Mac drawing app with a pressure-sensitive brush enabled, draw a light
   and a heavy stroke. Try tilt with a tilt-sensitive brush. Rest your palm
   during the stroke, then try **Pencil Only** with the Pencil lifted.
5. Disconnect and reconnect. Check that the same computer connects without a new code.
6. Disconnect, select **Extend**, and reconnect. Arrange the displays on the
   computer, then drag a window onto the iPad display. On Windows, install
   the virtual display driver first.

[Report the result on GitHub](https://github.com/efekurucay/usethatscreen/issues/new?title=%5BiPad%5D%20Device%20test).
Include the iPad and Pencil models, iPadOS version, computer OS and host build,
iPad build commit, drawing app and brush, and the first step that failed or passed.
