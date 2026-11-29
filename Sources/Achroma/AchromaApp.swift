import AppKit
import BulbKit
import SwiftUI

@main
struct AchromaApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var store: LightStore
    @State private var presence: Presence
    private let scenes: [LightScene]

    init() {
        let store = LightStore(link: CoreBluetoothLink())
        _store = State(initialValue: store)
        _presence = State(initialValue: Presence(setInUse: store.setInUse))
        scenes = SceneStorage().load()
    }

    var body: some Scene {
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
            Image(systemName: store.displayed?.isOn == true ? "lightbulb.fill" : "lightbulb")
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView()
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.appearance = NSAppearance(named: .darkAqua)
        if Self.launchedAsLoginItem { closeMainWindowUnseen() }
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

    /// SwiftUI gives the `Window` scene's NSWindow the scene's id and keeps it after it closes.
    private var mainWindow: NSWindow? {
        NSApp.windows.first { $0.identifier?.rawValue == "main" }
    }

    /// The menu bar panel keeps working with the window closed.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}
