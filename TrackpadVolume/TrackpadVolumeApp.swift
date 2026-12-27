import AppKit
import SwiftUI

/// App entry point: a menu bar icon only (no Dock icon, no window; see LSUIElement).
@main
struct TrackpadVolumeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra {
            MenuBarView(model: appDelegate.model)
        } label: {
            MenuBarIconLabel(icon: appDelegate.model.icon)
        }
        .menuBarExtraStyle(.window)
    }
}

/// Owns the single AppModel and handles launch and quit.
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()

    func applicationDidFinishLaunching(_ notification: Notification) {
        model.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Covers every way of quitting (menu, logout, restart): always give the pointer back.
        model.shutdown()
    }
}
