import AppKit
import BulbKit
import QuartzCore
import Testing

@testable import AchromaUI

@MainActor
struct EffectDotTests {
    static func isMoving(_ view: EffectView) -> Bool { view.layer?.sublayers?.first?.animationKeys()?.isEmpty == false }

    /// The effect rows are buttons. A click that lands on the dot must reach the row's button, not stop at the dot.
    @Test func aClickOnADotGoesToItsRow() {
        let view = EffectView(.dot)
        #expect(view.hitTest(NSPoint(x: 5, y: 5)) == nil, "the dot took the click its effect button should get")
    }

    /// A dot that scrolls out of the sidebar's lazy grid leaves the layer tree, and Core Animation removes a
    /// finished-on-removal animation then. Back in view, the dot must still move.
    @Test func aDotThatLeavesTheLayerTreeStillMovesWhenBack() {
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 50, height: 50), styleMask: [], backing: .buffered, defer: false)
        let view = EffectView(.dot)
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
        let view = EffectView(.dot)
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

    static func loop(of view: EffectView) -> CAKeyframeAnimation? {
        view.layer?.sublayers?.first?.animation(forKey: "backgroundColor") as? CAKeyframeAnimation
    }

    /// What moves the effect clock without moving Core Animation's.
    enum ClockJump: CaseIterable {
        /// Core Animation's clock stops while the Mac sleeps, and the effect clock does not.
        case wake
        /// Setting the time, by hand or from a time server, moves the effect clock alone.
        case clockSet

        @MainActor func post() {
            switch self {
            case .wake: NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
            case .clockSet: NotificationCenter.default.post(name: .NSSystemClockDidChange, object: nil)
            }
        }
    }

    /// How far the dot's color is from the orb's at this moment, in 255ths.
    static func gapFromClock(_ view: EffectView, _ effect: Effect, speed: UInt8) throws -> Double {
        let shown = try #require(view.layer?.sublayers?.first?.presentation()?.backgroundColor?.components)
        let clock = effect.preview(at: EffectClock.time(.now, speed: speed))
        return max(abs(shown[0] - clock.r), abs(shown[1] - clock.g), abs(shown[2] - clock.b)) * 255
    }

    /// After the effect clock jumps ahead of Core Animation's, the dot must catch up with the orb.
    @Test(arguments: ClockJump.allCases) func aClockJumpBringsTheDotBackToTheOrb(jump: ClockJump) throws {
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 50, height: 50), styleMask: [], backing: .buffered, defer: false)
        let view = EffectView(.dot)
        window.contentView?.addSubview(view)
        view.show(.prism, speed: Effect.defaultSpeed, moving: true)
        CATransaction.flush()
        // As if Core Animation's clock had stood still for a third of a pass while the effect clock ran on. Two thirds
        // ahead is the same place in the loop, and keeps the layer's time past the loop's start, so the loop still plays.
        let layer = try #require(view.layer?.sublayers?.first)
        layer.timeOffset += 2 * Effect.prism.previewLoop.period / 3
        CATransaction.flush()
        #expect(try Self.gapFromClock(view, .prism, speed: Effect.defaultSpeed) > 10)

        jump.post()
        CATransaction.flush()
        let gap = try Self.gapFromClock(view, .prism, speed: Effect.defaultSpeed)
        #expect(gap < 3, "the dot is \(gap)/255 off the orb after the \(jump)")
    }

    /// The orb, its glow, and the brightness pill are cut out of a field. A field smaller than its view leaves them dark.
    @Test func aFieldFillsItsViewAsTheViewChangesSize() throws {
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 400, height: 100), styleMask: [], backing: .buffered, defer: false)
        let view = EffectView(.field)
        window.contentView?.addSubview(view)
        view.show(.prism, speed: Effect.defaultSpeed, moving: true)
        for size in [CGSize(width: 250, height: 44), .zero, CGSize(width: 90, height: 60)] {
            view.setFrameSize(size)
            CATransaction.flush()
            #expect(view.layer?.sublayers?.first?.frame == CGRect(origin: .zero, size: size))
        }
        #expect(try Self.gapFromClock(view, .prism, speed: Effect.defaultSpeed) < 3)
    }

    /// `PreviewLoopTests` checks the loop played in straight lines from color to color and back to the first. This is
    /// the dot playing it that way.
    @Test func aDotPlaysItsLoopTheWayTheLoopTestsAssume() throws {
        let view = EffectView(.dot)
        view.show(.sparkle, speed: Effect.defaultSpeed, moving: true)
        let animation = try #require(Self.loop(of: view))
        let values = try #require(animation.values as? [CGColor])
        #expect(animation.calculationMode == .linear)
        #expect(values.count == Effect.sparkle.previewLoop.colors.count + 1)
        #expect(values.first == values.last, "the loop does not blend back to its first color")
    }

    /// A dragged speed slider changes the speed many times a second. Adding the loops again on each step sends every
    /// dot's keyframes to Core Animation again: about 25 ms a step for the 12 dots in a release build. The loop stays,
    /// and the dot still agrees with the orb at the new speed.
    @Test func aSpeedChangeKeepsTheLoopAndMovesToTheNewSpeed() throws {
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 50, height: 50), styleMask: [], backing: .buffered, defer: false)
        let view = EffectView(.dot)
        window.contentView?.addSubview(view)
        view.show(.prism, speed: Effect.defaultSpeed, moving: true)
        CATransaction.flush()
        let before = try #require(Self.loop(of: view))
        view.show(.prism, speed: 220, moving: true)
        CATransaction.flush()
        #expect(Self.loop(of: view) === before, "the speed change added the loop again")

        // Right after the change only the starting point shows. A while later the rate does too.
        Thread.sleep(forTimeInterval: 0.3)
        CATransaction.flush()
        let gap = try Self.gapFromClock(view, .prism, speed: 220)
        #expect(gap < 3, "the dot is \(gap)/255 off the orb at the new speed")
    }
}
