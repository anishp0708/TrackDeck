# TrackDeck

A small macOS menu bar app that adds trackpad gestures while you hold Command: the edges
of your trackpad become volume and brightness sliders, the top-right corner becomes a
play/pause button, the bottom edge scrubs through whatever media is playing, and adding
Shift lets you swipe sideways anywhere to switch desktop spaces, or up and down to scroll.

```
 With Command:
 ┌──────────────────────────────┬────────────┬──────┐
 │                              │ volume bar │ play │  top 15%
 │                              └────────────┼──────┤
 │                                           │ bri- │
 │                                           │ ght- │
 │                                           │ ness │
 │                                           │      │
 ├───────────────────────────────────────────┤      │
 │        scrub media (Command, slide)       │      │  bottom 15%
 └───────────────────────────────────────────┴──────┘
                                 half way     90%

 With Command + Shift, anywhere on the trackpad:
   swipe sideways ← → to switch spaces, slide up and down ↑ ↓ to scroll.
```

- **Volume:** hold **Command**, put one finger on the top strip (from the middle of the
  trackpad to just before the corner), and slide: right for louder, left for quieter.
- **Brightness:** hold **Command**, put one finger on the right edge below the corner, and
  slide: up for brighter, down for dimmer.
- **Play/Pause:** hold **Command** and double-tap the top-right corner to pause whatever is
  playing, or play it again if it's paused. A single tap does nothing. The widget shows
  **Playing** or **Paused** once the app confirms it, "Play/Pause" if that can't be read,
  and "Nothing playing" (and does nothing) when there's nothing to play.
- **Switch spaces:** hold **Command** and **Shift**, put one finger anywhere on the
  trackpad (edges and corners too), and swipe sideways: left moves to the space on the left,
  right moves to the space on the right. One swipe moves one space; lift and swipe again for
  another. It only changes which desktop you're looking at and never moves a window.
  Command + Shift + click still clicks normally. One touch moves one space at most, however
  far you swipe. While a switch is still sliding, another swipe is ignored completely (it's
  never saved for later); as soon as the slide has finished, the next swipe works. You
  don't need to let go of Command and Shift in between.
- **Scroll:** hold **Command** and **Shift**, put one finger anywhere on the trackpad, and
  slide up or down. Whatever is under the pointer scrolls, smoothly and following your
  finger, in the direction set by **Natural scrolling** in System Settings › Trackpad. The
  pointer is locked from the moment your finger lands until you lift it, and every scroll
  event, glide included, goes to that spot, so the scroll stays in the window it started
  in. (While a Command + Shift finger is down, the real pointer is hidden and an identical
  picture of it is shown in its place; see Notes.) Moving slowly, the page moves exactly as far as your finger (worked
  out from the trackpad's and the screen's real sizes); moving fast, it goes further, like a
  real trackpad. Lift while still moving and it glides and slows down like a normal
  two-finger scroll, even if you let go of Command and Shift; stop before lifting and it
  just stops. Touching the trackpad, clicking, pressing a key or switching app stops the
  glide at once (letting go of Command or Shift doesn't). Nothing is clicked. Vertical only;
  there's no widget on screen. Change how far it goes with **Scroll speed** in the menu.
- **Scrub media:** hold **Command** (on its own, without Shift, Control or Option), put one
  finger on the bottom edge (from the left edge to just before the brightness bar), and
  slide: right to go forward, left to go back. The widget shows where you'll land, like
  `1:24 / 3:50`; the media only jumps once, when you lift your finger. Lift and slide again
  while still holding Command to keep going. To cancel, let go of Command or put down a
  second finger before lifting; the media stays where it was.

The areas never overlap. Where your finger first lands, and which keys are held at that
moment, decide what it does until you lift it. With Command + Shift, only a space swipe or a
scroll can start, wherever the finger lands; volume, brightness, scrubbing and play/pause
need Command without Shift. A Command + Shift touch waits until the finger has moved a
little (3% of the trackpad's width): mostly up and down is a scroll, mostly sideways is a
space swipe, and close to diagonal keeps waiting until one way is clearly ahead (1.5 times
the other). Once chosen it stays that way until you lift: a scroll that drifts sideways
never switches spaces, and a space swipe that drifts up or down never scrolls. A scroll
stops if you let go of Command or Shift (letting go just as you lift still glides), put
down a second finger, or the touch data stops. Pressing or letting go of Shift partway never turns one gesture into another:
Shift during a volume or brightness slide lets it carry on, and a corner double tap with
Shift held (or Shift changing between the taps) does nothing. A volume slide can run through
the corner to the edge, and a brightness slide can run up through the corner to the top,
without ever playing or pausing. A space swipe or scroll can cross any area and only does
its own job,
and a media scrub can run into the brightness bar and up to about a third of the way up the
pad and only scrubs.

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
  area into another never changes the other setting.
- Play/Pause works with whatever macOS shows as "Now Playing" (Spotify, Music, a video in
  your browser, …), through the same media helper as scrubbing. It never touches the volume.
  If there's nothing to play it sends nothing, so the Music app never opens by surprise. If
  the helper isn't available (or refuses), it presses the system Play/Pause key instead,
  never both. The corner taps never Command-click whatever is under the pointer (this needs
  the Accessibility permission).
- Muting with the keyboard still shows in the widget and the menu bar icon, and raising the
  volume with the gesture unmutes.
- Switching spaces uses your **Move left a space** and **Move right a space** shortcuts from
  System Settings › Keyboard › Keyboard Shortcuts › Mission Control, whatever keys they're set
  to. If one is turned off, the menu says so (the app never turns it on for you). At the
  first or last space nothing happens. The Sensitivity setting doesn't affect this swipe.
- macOS ignores a space shortcut sent while a slide is still animating, so only one switch
  runs at a time and swipes made during it are ignored. The next swipe works as soon as
  macOS reports the change, straight away if the switch couldn't start (first or last
  space, shortcut off), and after 1.5 s at most if the change is never reported, so it can
  never get stuck. Sleep, quit and turning the app off reset it.
- Scrolling sends pixel-based, continuous scroll events with the same began / changed /
  ended and glide phases as a real trackpad, so apps treat it like one. They come from the
  app's own event source with every modifier key cleared, so holding Command and Shift
  doesn't turn the scroll sideways or into a zoom (checked in Safari, Chrome, Xcode, Finder
  and Preview). Posting events like that makes macOS report Command and Shift as released,
  so the app follows the keyboard's own modifier-key events instead (with the Accessibility
  permission) and never mistakes its own scroll for you letting go. It moves once per screen refresh (120 times a second on a 120 Hz screen),
  from a background thread that gets the touch data straight from the trackpad: the finger's
  path is replayed about 14 ms behind and lightly smoothed (about 8 ms), so the page stays
  under 30 ms behind your finger and never moves in steps. A resting finger keeps the page
  still. The glide starts at exactly the speed the page was moving, worked out from the last
  70 ms of movement. Every number for this is in `GestureConstants` (Settings.swift), under
  "Scrolling feel", for tuning. Scrolling stops, glide included, on sleep, quit, or turning
  the app off, and always sends its "ended" event so no app is left mid-scroll. Normal
  two-finger scrolling is untouched.
- Scrubbing works with whatever macOS shows as "Now Playing" (Spotify, Music, a video in
  your browser, …), playing or paused. It starts from where the media is, so touching never
  makes it jump. A full slide across the trackpad covers the whole track, but at most 10
  minutes, so long videos stay precise. It never jumps past 1 second before the end. If
  nothing is playing the widget says "Nothing playing"; for live streams, media without a
  length, or media that doesn't allow skipping it says "Can't skip this"; and nothing is
  changed. If the track changes while you slide, the jump is cancelled. The Sensitivity
  setting doesn't affect scrubbing.
- **Pointer animation:** during a Command + Shift swipe or scroll the pointer stretches
  toward your finger like soft rubber, with its far end staying put. It grows quickly at
  first, then gets harder to pull, up to about 1.6 times its length, and gets a little
  thinner as it lengthens. It only starts once the swipe's direction is decided. Sideways
  it stays stretched while your finger is down, and the space switches at exactly the same
  moment as without it. Up and down it stretches while you scroll and stays stretched if
  your finger holds still; changing direction passes smoothly through normal. When you lift,
  it springs back to its exact shape with one small, soft overshoot in about 0.35 s, even
  while the page is still gliding. The pointer is free the moment you lift, and moving it
  during the spring back ends the animation at once. A swipe during the spring back carries
  on from the current shape. It's a real spring, worked out from the time that has passed,
  so it looks the same at 60 and 120 frames a second, and it never holds up the scroll or
  the space switch. With **Reduce Motion** on (System Settings › Accessibility › Display),
  or **Pointer animation** off in the menu, the pointer just stays still. Every number for
  it is in `GestureConstants` (Settings.swift), under "Pointer stretch".
- Menu bar icon that shows the current volume, plus a menu with the output device,
  volume, brightness, an Enabled switch, Sensitivity and Scroll speed sliders, a Pointer
  animation switch (on by default) and live touch data.
- Runs in the background with no Dock icon or window.

## How to use

1. Launch the app. A slider icon appears in the menu bar.
2. Allow the Accessibility permission when asked (see below).
3. Hold Command, touch the top strip of the trackpad, and slide left or right to change
   the volume. Or touch the right edge and slide up or down to change the brightness. Or
   double-tap the top-right corner to play or pause.
4. Hold Command and Shift and swipe sideways anywhere on the trackpad to switch spaces, or
   slide up and down to scroll.
5. Hold Command and slide along the bottom edge to scrub through what's playing.
6. Click the menu bar icon to change sensitivity, turn the gestures off, or quit.

## Building

Requirements: a Mac with a trackpad, macOS 27 or later, and Xcode 27 or later.

1. Open `TrackpadVolume.xcodeproj` in Xcode.
2. Select the **TrackpadVolume** target, open **Signing & Capabilities**, and choose your
   own **Team** (a free Personal Team is fine). Signing with a team keeps macOS from
   asking for the Accessibility permission again after every rebuild.
3. Choose the **TrackpadVolume** scheme and **My Mac**, then press **⌘R**. (The project,
   target and scheme keep their original name; the app they build is TrackDeck.app.)

Unit tests for the gesture logic run with **⌘U**.

## Accessibility permission

TrackDeck needs the **Accessibility** permission to keep the pointer still while you
change the volume or brightness, switch spaces or scroll, to stop the play/pause taps from
also clicking, to send the space-switching shortcuts and the scroll events, to notice a key
press that should stop a glide, and to press the Play/Pause key when the media helper isn't
available. The first time it runs, macOS asks for it; you can also allow it in
**System Settings › Privacy & Security › Accessibility**. The app's menu shows whether
the permission is granted. Volume and brightness control themselves work without it.

## Notes

- Reading raw trackpad touches uses Apple's private MultitouchSupport framework, changing
  brightness uses the private DisplayServices framework, and hiding the pointer from a
  background app uses a private WindowServer setting. All are loaded at runtime, and the app
  keeps working (with reduced features) if they're unavailable. Because
  of this, and because App Sandbox is off, the app is not suitable for the Mac App Store.
- Knowing what's playing and jumping within it uses
  [mediaremote-adapter](https://github.com/ungive/mediaremote-adapter) by Jonas van den Berg
  and contributors (BSD 3-Clause License), pinned to commit
  `9e9dcbe4f05e322a35e818c256b3e960c3a74f28`. Its source is in `MediaRemoteAdapter/`, with its
  `LICENSE`; it's used for scrubbing and Play/Pause. Xcode builds it as a framework that's
  signed with the app and shipped inside it, licence included. The app runs it with the
  system's `/usr/bin/perl` (that's how it's allowed to reach macOS's private MediaRemote
  framework): one background process that reports changes, plus a short one for each jump
  or play/pause. It's stopped on quit, sleep, or when the app is
  turned off, and a small wrapper stops it even if the app crashes. If it fails, it isn't
  restarted; the menu shows "Media control unavailable" and the other gestures keep working.
  A macOS update could break it.
- Keeping the pointer still: the trackpad moves the real pointer before any app can stop
  it, and macOS keeps its own pointer position moving even when the movement events are
  swallowed. So while a gesture holds the pointer, the app puts it back on the locked spot
  on every movement, touch frame and (while scrolling) screen refresh. That alone still
  lets it twitch by a few points, so during a Command + Shift touch the real pointer is
  hidden and a picture of it (the same shape, at your Pointer size setting, drawn sharply
  for the screen) is shown in its place; that picture is what stretches. It shows on every
  space and display and next to full-screen apps, stays put while spaces slide, and clicks
  and scrolls pass straight through it. The picture always appears before the real pointer
  is hidden, and the real pointer always comes back (on exactly that spot) before the
  picture goes: on lift, letting go of a key, a second finger, a click, touch data stopping,
  sleep, quit or turning the app off. If the pointer's image can't be read, no picture is
  shown and the real pointer stays visible.
- Some outputs (for example many HDMI displays) have no software volume control; the app
  shows this instead of changing anything. Likewise, brightness only works on the built-in
  display; with the lid closed the widget shows "No brightness control".
