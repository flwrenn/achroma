import AppKit
import BulbKit
import SwiftUI

package struct AchromaApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var store: LightStore
    @State private var presence: Presence
    private let scenes: [LightScene]

    package init() {
        let store = Launch.makeStore()
        _store = State(initialValue: store)
        _presence = State(initialValue: Presence(setInUse: store.setInUse, setDiscovering: store.setDiscovering))
        scenes = SceneStorage(defaults: Launch.defaults).load()
        // The menu bar would otherwise show the state from before the sleep until the next timed check.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { store.checkReleasedLights() }
        }
    }

    package var body: some Scene {
        Window("Achroma", id: "main") {
            MainWindow(scenes: scenes)
                .environment(store)
                .environment(presence)
        }
        .defaultSize(width: 680, height: 620)
        .windowResizability(.contentMinSize)
        .windowToolbarStyle(.unified(showsTitle: true))

        MenuBarExtra {
            MenuPanel(scenes: scenes)
                .environment(store)
                .environment(presence)
        } label: {
            Image(systemName: store.lights.contains { $0.displayed?.isOn == true } ? "lightbulb.fill" : "lightbulb")
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView()
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var openWindows: Set<NSWindow> = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.appearance = NSAppearance(named: .darkAqua)
        openWindows = Set(NSApp.windows.filter { isOrdinaryWindow($0) && ($0.isVisible || $0.isMiniaturized) })
        let center = NotificationCenter.default
        center.addObserver(
            self, selector: #selector(windowBecameKey), name: NSWindow.didBecomeKeyNotification, object: nil)
        center.addObserver(
            self, selector: #selector(windowWillClose), name: NSWindow.willCloseNotification, object: nil)
        if Self.launchedAsLoginItem { closeMainWindowUnseen() }
        updateActivationPolicy()
    }

    private func isOrdinaryWindow(_ window: NSWindow) -> Bool {
        window.styleMask.contains(.titled) && !(window is NSPanel)
    }

    @objc private func windowBecameKey(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, isOrdinaryWindow(window) else { return }
        openWindows.insert(window)
        updateActivationPolicy()
    }

    @objc private func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, openWindows.remove(window) != nil else { return }
        updateActivationPolicy()
    }

    private func updateActivationPolicy() {
        let policy: NSApplication.ActivationPolicy = openWindows.isEmpty ? .accessory : .regular
        guard NSApp.activationPolicy() != policy else { return }
        NSApp.setActivationPolicy(policy)
        if policy == .regular { NSApp.activate() }
    }

    /// macOS marks the event that launches a login item. The event is current only while the app finishes launching.
    private static var launchedAsLoginItem: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent else { return false }
        return event.eventID == kAEOpenApplication
            && event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }

    /// A login start stays in the menu bar. SwiftUI has already ordered the window in by now, but nothing has
    /// been drawn yet, so closing it without the close animation keeps it off the screen (measured: the window
    /// server never lists it, while an animated close shows it for about 250 ms).
    private func closeMainWindowUnseen() {
        if let window = mainWindow {
            let behavior = window.animationBehavior
            window.animationBehavior = .none
            window.close()
            window.animationBehavior = behavior
        }
        loginLog.notice("started as a login item; the window stays closed")
    }

    /// Opening Achroma again from a launcher or the Dock while it runs with its window closed, which is how it
    /// sits after a login start. The original build did not bring a closed `Window` back for this event,
    /// so the window is shown here. `hasVisibleWindows` is not the test, because an
    /// open Settings window counts. A minimized window is left to AppKit, which restores it.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if let window = mainWindow, !openWindows.contains(window) {
            openWindows.insert(window)
            updateActivationPolicy()
            window.makeKeyAndOrderFront(nil)
        }
        return true
    }

    /// SwiftUI gives the `Window` scene's NSWindow the scene's id and keeps it after it closes.
    private var mainWindow: NSWindow? {
        NSApp.windows.first { $0.identifier?.rawValue == "main" }
    }

    /// The menu bar panel keeps working with the window closed.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}
