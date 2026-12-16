import AppKit
import BulbKit
import SwiftUI

/// `Achroma --snapshot <dir>`: pictures of the window and the panel on simulated bulbs, for reviewing the interface
/// without a screen or a bulb. Nothing is shown: each picture is a hosting view in a window that is never ordered in.
@MainActor
package enum Snapshots {
    struct Scenario {
        enum Surface { case window, panel }

        let name: String
        let surface: Surface
        let lights: Int
        var allLights = false
        var lightsSidebar = false
        var addingLight = false
        /// Adds and selects one more light whose bulb is not in range.
        var lightOutOfRange = false
        /// Released and reopened, pictured before the bulb reports again.
        var reading = false
    }

    static let scenarios = [
        Scenario(name: "window-1-light", surface: .window, lights: 1),
        Scenario(name: "window-1-light-reading", surface: .window, lights: 1, reading: true),
        Scenario(name: "window-3-lights-one", surface: .window, lights: 3, lightsSidebar: true),
        Scenario(name: "window-3-lights-all", surface: .window, lights: 3, allLights: true, lightsSidebar: true),
        Scenario(name: "window-3-lights-closed", surface: .window, lights: 3),
        Scenario(name: "window-6-lights-all", surface: .window, lights: 6, allLights: true, lightsSidebar: true),
        Scenario(name: "window-3-lights-add", surface: .window, lights: 3, lightsSidebar: true, addingLight: true),
        Scenario(
            name: "window-3-lights-unreachable", surface: .window, lights: 3, lightsSidebar: true, lightOutOfRange: true
        ),
        Scenario(name: "panel-1-light", surface: .panel, lights: 1),
        Scenario(name: "panel-1-light-reading", surface: .panel, lights: 1, reading: true),
        Scenario(name: "panel-3-lights-all", surface: .panel, lights: 3, allLights: true),
        Scenario(name: "panel-3-lights-one", surface: .panel, lights: 3),
        Scenario(name: "panel-3-lights-unreachable", surface: .panel, lights: 3, lightOutOfRange: true),
    ]

    private static let scale: CGFloat = 2

    package static func run(directory: String?) -> Never {
        guard let directory else {
            FileHandle.standardError.write(Data("usage: Achroma --snapshot <directory>\n".utf8))
            exit(64)
        }
        // An accessory app has no Dock icon, and nothing here orders a window in.
        NSApplication.shared.setActivationPolicy(.accessory)
        NSApp.appearance = NSAppearance(named: .darkAqua)
        do {
            let directory = URL(fileURLWithPath: directory, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            for scenario in scenarios {
                let file = directory.appendingPathComponent(scenario.name + ".png")
                try render(scenario).write(to: file)
                print(file.path)
            }
            exit(0)
        } catch {
            FileHandle.standardError.write(Data("snapshot failed: \(error)\n".utf8))
            exit(1)
        }
    }

    private struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    private static func render(_ scenario: Scenario) throws -> Data {
        // Lights connect only while the store is in use. It stays in use here: the Presence below is not wired to
        // it, so the idle release never starts unless a scenario asks for it.
        let store = Simulation.store(
            lights: scenario.lights, defaults: nil, connectDelay: scenario.reading ? .seconds(1) : .zero,
            idleDisconnectDelay: scenario.reading ? .zero : LightStore.defaultIdleDisconnectDelay)
        if scenario.allLights { store.select(.all) }
        try wait("the simulated lights to connect") {
            store.lights.allSatisfy { $0.connection == .connected && $0.reported != nil && $0.name != nil }
        }
        if scenario.reading {
            store.setInUse(false)
            try wait("the simulated lights to be released") { store.lights.allSatisfy { $0.connection == .idle } }
            // The reconnect takes the connect delay, longer than the picture takes, so the bulb has not reported.
            store.setInUse(true)
        }
        if scenario.lightOutOfRange {
            let light = store.add(BulbID(UUID()))
            try wait("the light out of range to be given up") { light.connection == .unreachable }
        }
        let scenes = SceneStorage.seeds
        let presence = Presence(setInUse: { _ in }, setDiscovering: { _ in })
        presence.addingLight = scenario.addingLight
        let png: Data
        switch scenario.surface {
        case .window:
            Launch.defaults.set(true, forKey: "sidebarOpen")
            Launch.defaults.set(scenario.lightsSidebar, forKey: "lightsSidebarOpen")
            let content = MainWindow(scenes: scenes).environment(store).environment(presence)
            let width = 680 + (scenario.lightsSidebar ? Sidebar.lights.width : 0)
            png = try picture(
                of: content, size: CGSize(width: width, height: 620),
                style: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView])
        case .panel:
            let content = MenuPanel(scenes: scenes).environment(store).environment(presence)
            png = try picture(of: content, size: nil, style: [.borderless])
        }
        if scenario.reading, !store.lights.allSatisfy(\.isUnconfirmed) {
            throw Failure(description: "\(scenario.name): the bulb reported before the picture was taken")
        }
        return png
    }

    /// Hosts the view in a window that stays off screen and draws it into a bitmap. `nil` size fits the content.
    private static func picture(of content: some View, size: CGSize?, style: NSWindow.StyleMask) throws -> Data {
        let host = NSHostingView(rootView: content.transaction { $0.disablesAnimations = true })
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: size ?? host.fittingSize), styleMask: style, backing: .buffered,
            defer: false)
        window.title = "Achroma"
        window.toolbarStyle = .unified
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        settle()
        if size == nil { window.setContentSize(host.fittingSize) }
        settle()

        let view = host.superview ?? host
        view.layoutSubtreeIfNeeded()
        let bounds = view.bounds
        guard
            let bitmap = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(bounds.width * scale), pixelsHigh: Int(bounds.height * scale),
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                bytesPerRow: 0, bitsPerPixel: 0
            )
        else { throw Failure(description: "no bitmap of \(bounds.size)") }
        bitmap.size = bounds.size
        view.cacheDisplay(in: bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else {
            throw Failure(description: "no PNG")
        }
        return png
    }

    /// Lets the main run loop turn so tasks, layout, and SwiftUI updates land.
    private static func settle(for seconds: TimeInterval = 0.15) {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds))
    }

    private static func wait(_ what: String, until condition: () -> Bool) throws {
        let deadline = Date(timeIntervalSinceNow: 5)
        while !condition() {
            guard Date() < deadline else { throw Failure(description: "timed out waiting for \(what)") }
            settle(for: 0.01)
        }
    }
}
