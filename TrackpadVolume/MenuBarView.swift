import SwiftUI

/// The panel shown when clicking the menu bar icon.
struct MenuBarView: View {
    @Bindable var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            LabeledContent("Output", value: model.volume.deviceName)

            if model.volume.isSupported {
                LabeledContent("Volume", value: volumeText)
            } else {
                Text("This device doesn't support volume control")
                    .foregroundStyle(.secondary)
            }

            // Refreshed each time the menu opens (see AppModel.refreshBrightnessWhenMenuOpens).
            LabeledContent("Brightness", value: brightnessText)

            if let problem = trackpadProblem {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if model.media.isUnavailable {
                Label("Media control unavailable", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }

            if !model.disabledSpaceShortcuts.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Label(spaceShortcutProblem, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Open Keyboard Settings…") {
                        model.openKeyboardSettings()
                    }
                }
            }

            if GestureConstants.freezePointerDuringGesture {
                if model.pointerFreezeAvailable {
                    LabeledContent("Accessibility", value: "Granted")
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        LabeledContent("Accessibility", value: "Not granted")
                        Text("Needed to keep the pointer still while you use a gesture, to switch spaces, to scroll, and for the Play/Pause key fallback.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Open Accessibility Settings…") {
                            model.openAccessibilitySettings()
                        }
                    }
                }
            }

            Divider()

            Toggle("Enabled", isOn: $model.isEnabled)

            VStack(alignment: .leading, spacing: 2) {
                Text("Sensitivity: \(sensitivityPerSwipe) per swipe")
                Slider(value: $model.sensitivity, in: GestureConstants.sensitivityRange, step: 0.05)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text("Scroll speed: \(scrollSpeedText)")
                Slider(value: $model.scrollSpeed, in: GestureConstants.scrollSpeedRange, step: 0.05)
            }

            Toggle("Pointer animation", isOn: $model.pointerAnimation)
                .help("Stretch the pointer during Command + Shift swipes and scrolls.")

            Toggle("Show touch data", isOn: $model.showTouchData)

            if model.showTouchData {
                touchData
            }

            Divider()

            Button("Quit TrackDeck") {
                model.shutdown()
                NSApplication.shared.terminate(nil)
            }
            .keyboardShortcut("q")
        }
        .toggleStyle(.switch)
        .padding(12)
        .frame(width: 280)
    }

    private var volumeText: String {
        guard let value = model.volume.volume else { return "—" }
        return value.formatted(.percent.precision(.fractionLength(0)))
    }

    private var brightnessText: String {
        guard let value = model.brightness.brightness else { return "No brightness control" }
        return value.formatted(.percent.precision(.fractionLength(0)))
    }

    /// Change for one slide across half the pad's width, e.g. "25%".
    private var sensitivityPerSwipe: String {
        let swipe = GestureConstants.sensitivityReferenceSwipe
        return (model.sensitivity * swipe).formatted(.percent.precision(.fractionLength(0)))
    }

    /// Command + Shift scroll speed, e.g. "100%" (100% feels like a normal two-finger scroll).
    private var scrollSpeedText: String {
        model.scrollSpeed.formatted(.percent.precision(.fractionLength(0)))
    }

    private var touchData: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let touch = model.liveTouch {
                Text("x: \(touch.x, format: .number.precision(.fractionLength(3)))   y: \(touch.y, format: .number.precision(.fractionLength(3)))")
                Text("Fingers: \(model.liveFingerCount)")
            } else {
                Text("No finger on trackpad")
            }
            Text("Command: \(model.liveCommandHeld ? "held" : "not held")")
            Text("Pointer: \(model.livePointerFrozen ? "frozen" : "free")")
        }
        .font(.system(.caption, design: .monospaced))
        .foregroundStyle(.secondary)
    }

    /// Which space shortcut is off, e.g. "“Move left a space” is turned off in Keyboard
    /// Shortcuts › Mission Control."
    private var spaceShortcutProblem: String {
        let names = model.disabledSpaceShortcuts.map { "“\(SpaceSwitcher.name(of: $0))”" }
        let list = names.joined(separator: " and ")
        let verb = names.count == 1 ? "is" : "are"
        return "\(list) \(verb) turned off in Keyboard Shortcuts › Mission Control, so swiping that way does nothing."
    }

    /// A message about trackpad reading problems, or nil if everything is fine.
    private var trackpadProblem: String? {
        if model.trackpad.layoutLooksWrong {
            return "Trackpad data looks wrong on this macOS version. Gesture disabled."
        }
        switch model.trackpad.status {
        case .running, .stopped:
            return nil
        case .noTrackpad:
            return "No trackpad found."
        case .unavailable(let message):
            return "Trackpad reading unavailable: \(message)"
        }
    }
}
