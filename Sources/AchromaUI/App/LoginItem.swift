import AppKit
import OSLog
import ServiceManagement
import SwiftUI

let loginLog = Logger(subsystem: "app.achroma", category: "login")

/// Achroma's own entry under System Settings > General > Login Items.
///
/// Nothing here is stored. The user can remove the entry in System Settings, so macOS is asked every time.
/// macOS keeps one entry per bundle identifier and repoints it at whichever copy of the app asks (measured), so
/// nothing asks before the Settings window is first opened. A development build that never opens Settings
/// leaves the installed copy's entry alone.
enum LoginItem {
    enum Status: Equatable {
        case off
        case on
        /// Registered, but macOS will not start Achroma until the user allows it under Login Items.
        case needsApproval
    }

    static var status: Status {
        switch SMAppService.mainApp.status {
        case .enabled: .on
        case .requiresApproval: .needsApproval
        // An app that has never registered reports `.notFound`, not `.notRegistered` (measured on macOS 27.2).
        case .notRegistered, .notFound: .off
        @unknown default: .off
        }
    }

    static func setEnabled(_ enabled: Bool) throws {
        if enabled {
            try SMAppService.mainApp.register()
        } else {
            try SMAppService.mainApp.unregister()
        }
    }
}

/// The Settings window (Cmd+,). It does not control the light, so it does not hold the bulb's connection.
struct SettingsView: View {
    @State private var status = LoginItem.Status.off
    @State private var failure: String?

    var body: some View {
        Form {
            Section {
                Toggle("Open at login", isOn: Binding(get: { status != .off }, set: setOpenAtLogin))
            } footer: {
                VStack(alignment: .leading, spacing: 8) {
                    if let failure {
                        Text(failure).foregroundStyle(Theme.alert)
                    }
                    if status == .needsApproval {
                        Text("macOS is holding this back. Allow Achroma in System Settings > General > Login Items.")
                        Button("Open Login Items Settings") { SMAppService.openSystemSettingsLoginItems() }
                    } else {
                        Text("Achroma starts in the menu bar without opening its window.")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .formStyle(.grouped)
        .frame(width: 420)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear(perform: refresh)
        // Coming back from System Settings, where the entry can be removed or allowed.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refresh()
        }
    }

    private func refresh() {
        status = LoginItem.status
    }

    private func setOpenAtLogin(_ enabled: Bool) {
        do {
            try LoginItem.setEnabled(enabled)
            failure = nil
        } catch {
            failure = error.localizedDescription
        }
        // Show what macOS did, not what was asked for.
        refresh()
        loginLog.notice(
            "open at login set to \(enabled); macOS reports \(String(describing: status), privacy: .public)")
    }
}
