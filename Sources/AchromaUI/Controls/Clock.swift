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

/// One of the two ways a view animates on its own clock, ticking while `Ticking.moves`. Use it only for what no loop can
/// play, such as the color of two effects at once. Each tick re-lays out and redraws the window, so for a loop of colors
/// known in advance use a Core Animation loop as `EffectView` does, which the window server plays with no work in the app.
/// `scripts/check.sh lint` rejects `TimelineView`, `phaseAnimator`, `keyframeAnimator`, and `repeatForever` anywhere
/// but here, and an explicit Core Animation animation or display link anywhere but in `EffectDot.swift`.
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

/// Skips every SwiftUI animation inside a window or panel that is off screen. Its clocks are paused then, but a bulb
/// update could still start a fade. The Core Animation loops of an effect play on, which costs nothing there.
struct StillOffScreen: ViewModifier {
    @Environment(\.isOnScreen) private var isOnScreen

    func body(content: Content) -> some View {
        content.transaction { transaction in
            guard !isOnScreen else { return }
            transaction.animation = nil
            transaction.disablesAnimations = true
        }
    }
}

/// Turns the view clockwise, a full turn every `period` seconds, for a state on its way, while `Ticking.moves`.
struct Spin: ViewModifier {
    let period: Double
    @Environment(\.isOnScreen) private var isOnScreen
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if Ticking.moves(running: true, onScreen: isOnScreen, reduceMotion: reduceMotion) {
            content.phaseAnimator([0.0, 360]) { content, degrees in
                content.rotationEffect(.degrees(degrees))
            } animation: { degrees in
                // Back to the start at once: a full turn looks the same, and turning back would run backwards.
                degrees == 360 ? .linear(duration: period) : nil
            }
        } else {
            content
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
