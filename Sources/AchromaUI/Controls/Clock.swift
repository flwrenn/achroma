import SwiftUI

extension EnvironmentValues {
    /// Whether the window or panel showing the view is on screen, as `Presence` hears it from `WindowBridge`.
    @Entry var isOnScreen = true
}

/// Whether an animation on its own clock moves. A `TimelineView` knows nothing of the window, and SwiftUI keeps a closed window's views. A
/// running effect kept a closed or hidden window redrawing 30 times a second, at 14% to 39% of a core on `--simulate` and
/// 25% in an installed app left running for days.
enum Ticking {
    static func moves(running: Bool, onScreen: Bool, reduceMotion: Bool) -> Bool {
        running && onScreen && !reduceMotion
    }
}

/// The only way a view animates on its own clock, ticking while `Ticking.moves`. `scripts/check.sh lint` rejects
/// `TimelineView`, `phaseAnimator`, `keyframeAnimator`, and `repeatForever` anywhere else.
struct Clock<Content: View>: View {
    let interval: TimeInterval
    var running = true
    @ViewBuilder let content: (Date) -> Content
    @Environment(\.isOnScreen) private var isOnScreen
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var moves: Bool { Ticking.moves(running: running, onScreen: isOnScreen, reduceMotion: reduceMotion) }

    var body: some View {
        TimelineView(.animation(minimumInterval: interval, paused: !moves)) {
            content($0.date)
        }
    }
}

/// Fades the view in and out, for a state on its way, while `Ticking.moves`.
/// Scoped to the view it modifies. A `withAnimation(.repeatForever)` once swept the sidebar's launch layout into the
/// same endless transaction, so the sidebar bounced for as long as the app ran.
struct Pulse: ViewModifier {
    @Environment(\.isOnScreen) private var isOnScreen
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if Ticking.moves(running: true, onScreen: isOnScreen, reduceMotion: reduceMotion) {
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
