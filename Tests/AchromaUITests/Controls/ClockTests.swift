import SwiftUI
import Testing

@testable import AchromaUI

/// A frame count would say more, but a window that is never ordered in ticks on a Mac with a display and never on
/// the CI runner, where the off-screen case then passed without the fix.
struct TickingTests {
    @Test func aClockMovesWhileRunningOnScreenWithMotionAllowed() {
        #expect(Ticking.moves(running: true, onScreen: true, reduceMotion: false))
    }

    @Test func aClockStopsWhileItsWindowIsOffScreen() {
        #expect(!Ticking.moves(running: true, onScreen: false, reduceMotion: false))
    }

    @Test func aClockStopsWhenNotRunningOrWithReduceMotion() {
        #expect(!Ticking.moves(running: false, onScreen: true, reduceMotion: false))
        #expect(!Ticking.moves(running: true, onScreen: true, reduceMotion: true))
    }
}

@MainActor
struct StillOffScreenTests {
    private struct Probe: NSViewRepresentable {
        let observe: (Transaction) -> Void

        func makeNSView(context: Context) -> NSView { NSView() }
        func updateNSView(_ view: NSView, context: Context) { observe(context.transaction) }
    }

    @Test(arguments: [false, true])
    func onlyOnScreenContentAnimates(onScreen: Bool) throws {
        var received: Transaction?
        let window = Probe { received = $0 }
            .modifier(StillOffScreen())
            .environment(\.isOnScreen, onScreen)
            .transaction {
                $0.animation = .linear
                $0.disablesAnimations = false
            }
        _ = NSHostingView(rootView: window).fittingSize
        let transaction = try #require(received)
        #expect(transaction.disablesAnimations == !onScreen)
        #expect(transaction.animation == (onScreen ? .linear : nil))
    }
}
