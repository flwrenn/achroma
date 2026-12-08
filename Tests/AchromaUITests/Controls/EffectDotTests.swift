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
}
