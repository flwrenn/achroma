import AppKit
import SwiftUI
import Testing

@testable import AchromaUI

@MainActor
struct ClockTests {
    @MainActor
    final class Frames {
        var dates: Set<Date> = []
    }

    /// Hosts a 30-a-second clock in a window that is never ordered in, as `--snapshot` does, and counts the distinct
    /// moments it drew in half a second.
    private func framesDrawn(onScreen: Bool, running: Bool = true) -> Int {
        let frames = Frames()
        let clock = Clock(interval: 1.0 / 30, running: running) { date in
            let _ = frames.dates.insert(date)
            Color.clear.frame(width: 10, height: 10)
        }
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 10, height: 10), styleMask: [.borderless], backing: .buffered,
            defer: false)
        window.contentView = NSHostingView(rootView: clock.environment(\.isOnScreen, onScreen))
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.5))
        window.contentView = nil
        return frames.dates.count
    }

    @Test func aClockTicksWhileItsWindowIsOnScreen() {
        #expect(framesDrawn(onScreen: true) > 5)
    }

    @Test func aClockDrawsOnceAndStopsWhileItsWindowIsOffScreen() {
        #expect(framesDrawn(onScreen: false) == 1, "a closed or hidden window kept redrawing for nobody")
    }

    @Test func aClockThatIsNotRunningDrawsOnce() {
        #expect(framesDrawn(onScreen: true, running: false) == 1)
    }
}
