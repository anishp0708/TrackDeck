# TrackpadVolume

A small macOS menu bar app that turns the edges of your trackpad into volume and
brightness sliders.

- **Volume:** hold **Command**, put one finger on the right half of the trackpad's top strip,
  and slide: right for louder, left for quieter.
- **Brightness:** hold **Command**, put one finger on the strip along the right edge, around
  the middle of the trackpad's height, and slide: up for brighter, down for dimmer.

Values glide in whole-percent steps, a small widget shows the level at the top of the
screen, and the pointer stays hidden and still while you slide. Without Command, the
trackpad works normally.

## Features

- Controls whatever output is active (built-in speakers, headphones, Bluetooth, …) and
  follows device switches automatically.
- Controls the built-in display's brightness (never below 1%, so the screen can't go
  black). Automatic brightness is left alone.
- Smooth, precise control: by default one full swipe across the volume zone changes the
  volume by 25%. Lift and slide again while holding Command to keep going.
- One Sensitivity setting for both, so the same finger distance gives the same change
  (the app reads the trackpad's real size to compare up/down with left/right travel).
- Whichever slide you start keeps control until you lift your finger, so sliding from one
  zone into the other never changes the other setting.
- Menu bar icon that shows the current volume, plus a menu with the output device,
  volume, brightness, an Enabled switch, a Sensitivity slider and live touch data.
- Runs in the background with no Dock icon or window.

## How to use

1. Launch the app. A slider icon appears in the menu bar.
2. Allow the Accessibility permission when asked (see below).
3. Hold Command, touch the top-right strip of the trackpad, and slide left or right to
   change the volume. Or touch the right edge halfway down and slide up or down to change
   the brightness.
4. Click the menu bar icon to change sensitivity, turn the gesture off, or quit.

## Building

Requirements: a Mac with a trackpad, macOS 27 or later, and Xcode 27 or later.

1. Open `TrackpadVolume.xcodeproj` in Xcode.
2. Select the **TrackpadVolume** target, open **Signing & Capabilities**, and choose your
   own **Team** (a free Personal Team is fine). Signing with a team keeps macOS from
   asking for the Accessibility permission again after every rebuild.
3. Choose the **TrackpadVolume** scheme and **My Mac**, then press **⌘R**.

Unit tests for the gesture logic run with **⌘U**.

## Accessibility permission

TrackpadVolume needs the **Accessibility** permission to keep the pointer still while you
change the volume. The first time it runs, macOS asks for it; you can also allow it in
**System Settings › Privacy & Security › Accessibility**. The app's menu shows whether
the permission is granted. Volume and brightness control themselves work without it.

## Notes

- Reading raw trackpad touches uses Apple's private MultitouchSupport framework, changing
  brightness uses the private DisplayServices framework, and hiding the pointer from a
  background app uses a private WindowServer setting. All are loaded at runtime, and the app
  keeps working (with reduced features) if they're unavailable. Because
  of this, and because App Sandbox is off, the app is not suitable for the Mac App Store.
- Some outputs (for example many HDMI displays) have no software volume control; the app
  shows this instead of changing anything. Likewise, brightness only works on the built-in
  display; with the lid closed the widget shows "No brightness control".
