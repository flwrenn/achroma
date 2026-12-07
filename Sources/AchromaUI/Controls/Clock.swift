import SwiftUI

extension EnvironmentValues {
    /// Whether the window or panel showing the view is on screen, as `Presence` hears it from `WindowBridge`.
    @Entry var isOnScreen = true
}

/// The only way a view animates on its own clock: it ticks while `running` and Reduce Motion is off.
/// `scripts/check.sh lint` rejects a `TimelineView` anywhere else.
struct Clock<Content: View>: View {
    let interval: TimeInterval
    var running = true
    @ViewBuilder let content: (Date) -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: interval, paused: !running || reduceMotion)) {
            content($0.date)
        }
    }
}

/// Fades the view in and out, for a state on its way, while Reduce Motion is off.
/// Scoped to the view it modifies. A `withAnimation(.repeatForever)` once swept the sidebar's launch layout into the
/// same endless transaction, so the sidebar bounced for as long as the app ran.
struct Pulse: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if !reduceMotion {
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
