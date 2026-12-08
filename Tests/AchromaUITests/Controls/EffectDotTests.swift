import AppKit
import BulbKit
import QuartzCore
import Testing

@testable import AchromaUI

@MainActor
struct EffectDotTests {
    static func isMoving(_ view: DotView) -> Bool { view.layer?.sublayers?.first?.animationKeys()?.isEmpty == false }

    /// The effect rows are buttons. A click that lands on the dot must reach the row's button, not stop at the dot.
    @Test func aClickOnADotGoesToItsRow() {
        let view = DotView()
        #expect(view.hitTest(NSPoint(x: 5, y: 5)) == nil, "the dot took the click its effect button should get")
    }

    /// A dot that scrolls out of the sidebar's lazy grid leaves the layer tree, and Core Animation removes a
    /// finished-on-removal animation then. Back in view, the dot must still move.
    @Test func aDotThatLeavesTheLayerTreeStillMovesWhenBack() {
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 50, height: 50), styleMask: [], backing: .buffered, defer: false)
        let view = DotView()
        window.contentView?.addSubview(view)
        view.show(.candle, speed: Effect.defaultSpeed, moving: true)
        CATransaction.flush()
        view.removeFromSuperview()
        CATransaction.flush()
        window.contentView?.addSubview(view)
        CATransaction.flush()
        #expect(Self.isMoving(view), "the dot stood still after coming back")
    }

    /// Core Animation starts an animation when its transaction commits, which can come well after `show` read the
    /// clock. The dot must still agree with the orb.
    @Test func aLateCommitStillShowsWhatTheClockShows() throws {
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 50, height: 50), styleMask: [], backing: .buffered, defer: false)
        let view = DotView()
        window.contentView?.addSubview(view)
        CATransaction.begin()
        view.show(.prism, speed: Effect.defaultSpeed, moving: true)
        Thread.sleep(forTimeInterval: 0.25)
        CATransaction.commit()
        CATransaction.flush()

        let shown = try #require(view.layer?.sublayers?.first?.presentation()?.backgroundColor?.components)
        let clock = Effect.prism.preview(at: EffectClock.time(.now, speed: Effect.defaultSpeed))
        let gap = max(abs(shown[0] - clock.r), abs(shown[1] - clock.g), abs(shown[2] - clock.b))
        #expect(gap * 255 < 3, "the dot is \(gap * 255)/255 off the orb after a commit 250 ms late")
    }

    static func loop(of view: DotView) -> CAKeyframeAnimation? {
        view.layer?.sublayers?.first?.animation(forKey: "backgroundColor") as? CAKeyframeAnimation
    }

    /// Core Animation's clock stops while the Mac sleeps, and the effect clock does not. After a wake the loop must
    /// start again from the clock, or every dot stays behind the orb by the time asleep.
    @Test func aWakeStartsTheLoopAgainFromTheClock() throws {
        let view = DotView()
        view.show(.prism, speed: Effect.defaultSpeed, moving: true)
        let before = try #require(Self.loop(of: view)).beginTime
        Thread.sleep(forTimeInterval: 0.05)
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
        let after = try #require(Self.loop(of: view)).beginTime
        #expect(after > before, "the loop kept the start it had before the sleep")
    }

    /// `PreviewLoopTests` checks the loop played in straight lines from color to color and back to the first. This is
    /// the dot playing it that way.
    @Test func aDotPlaysItsLoopTheWayTheLoopTestsAssume() throws {
        let view = DotView()
        view.show(.sparkle, speed: Effect.defaultSpeed, moving: true)
        let animation = try #require(Self.loop(of: view))
        let values = try #require(animation.values as? [CGColor])
        #expect(animation.calculationMode == .linear)
        #expect(values.count == Effect.sparkle.previewLoop.colors.count + 1)
        #expect(values.first == values.last, "the loop does not blend back to its first color")
    }
}
