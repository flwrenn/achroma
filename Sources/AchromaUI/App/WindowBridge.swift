import AppKit
import SwiftUI

/// Reaches the hosting NSWindow: configures it once and reports whether it is on screen.
struct WindowBridge: NSViewRepresentable {
    var configure: (NSWindow) -> Void = { _ in }
    let onVisibilityChange: (Bool) -> Void

    func makeNSView(context: Context) -> BridgeView { BridgeView() }

    func updateNSView(_ view: BridgeView, context: Context) {
        view.configure = configure
        view.onVisibilityChange = onVisibilityChange
    }

    final class BridgeView: NSView {
        var configure: (NSWindow) -> Void = { _ in }
        var onVisibilityChange: (Bool) -> Void = { _ in }
        private weak var observed: NSWindow?
        private var lastReported: Bool?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            if let observed {
                center.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: observed)
                center.removeObserver(self, name: NSWindow.willCloseNotification, object: observed)
            }
            observed = window
            guard let window else {
                report(false)
                return
            }
            center.addObserver(
                self, selector: #selector(occlusionChanged), name: NSWindow.didChangeOcclusionStateNotification,
                object: window)
            center.addObserver(
                self, selector: #selector(willClose), name: NSWindow.willCloseNotification, object: window)
            // Configuring changes SwiftUI state, which must not happen inside this layout pass.
            Task { @MainActor [configure] in
                configure(window)
                self.occlusionChanged()
            }
        }

        @objc private func occlusionChanged() {
            guard let window = observed else { return report(false) }
            report(window.isVisible && window.occlusionState.contains(.visible))
        }

        @objc private func willClose() { report(false) }

        private func report(_ visible: Bool) {
            guard visible != lastReported else { return }
            lastReported = visible
            onVisibilityChange(visible)
        }
    }
}

/// Tells the store when the window or the panel is on screen, so it can release the bulb when both are gone, and
/// when the window lists bulbs to add, so it keeps looking for them exactly that long.
@MainActor @Observable
final class Presence {
    private let setInUse: (Bool) -> Void
    private let setDiscovering: (Bool) -> Void
    private var inUse = false
    private var discovering = false

    var windowVisible = false { didSet { update() } }
    var panelVisible = false { didSet { update() } }
    /// The window shows the bulbs in range in place of its controls, to add one.
    var addingLight = false { didSet { update() } }

    init(setInUse: @escaping (Bool) -> Void, setDiscovering: @escaping (Bool) -> Void) {
        self.setInUse = setInUse
        self.setDiscovering = setDiscovering
        // Until a window reports in, nothing is on screen. A window appearing cancels the idle timer.
        setInUse(false)
    }

    private func update() {
        let now = windowVisible || panelVisible
        if now != inUse {
            inUse = now
            setInUse(now)
        }
        let listing = addingLight && windowVisible
        if listing != discovering {
            discovering = listing
            setDiscovering(listing)
        }
    }
}
