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
    }

    /// The menu bar panel keeps working with the window closed.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}
