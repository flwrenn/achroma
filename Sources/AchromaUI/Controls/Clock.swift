import SwiftUI

extension EnvironmentValues {
    /// Whether the window or panel showing the view is on screen, as `Presence` hears it from `WindowBridge`.
    @Entry var isOnScreen = true
}

/// The only way a view animates on its own clock: it ticks while `running`, its window or panel is on screen, and
/// Reduce Motion is off. A `TimelineView` knows nothing of the window, and SwiftUI keeps a closed window's views. A
/// running effect kept a closed or hidden window redrawing 30 times a second, at 10% of a core on `--simulate` and
/// 25% in an installed app left running for days. `scripts/check.sh lint` rejects a `TimelineView` anywhere else.
struct Clock<Content: View>: View {
    let interval: TimeInterval
    var running = true
    @ViewBuilder let content: (Date) -> Content
    @Environment(\.isOnScreen) private var isOnScreen
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: interval, paused: !running || !isOnScreen || reduceMotion)) {
            content($0.date)
        }
    }
}

/// Fades the view in and out, for a state on its way, while its window is on screen and Reduce Motion is off.
/// Scoped to the view it modifies. A `withAnimation(.repeatForever)` once swept the sidebar's launch layout into the
/// same endless transaction, so the sidebar bounced for as long as the app ran.
struct Pulse: ViewModifier {
    @Environment(\.isOnScreen) private var isOnScreen
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if isOnScreen && !reduceMotion {
            content.phaseAnimator([1.0, 0.25]) { content, opacity in
                content.opacity(opacity)
            } animation: { _ in
                .easeInOut(duration: 0.6)
            }
        } else {
            content
        }
    }
}
