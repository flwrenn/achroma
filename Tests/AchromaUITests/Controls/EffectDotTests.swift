import AppKit
import BulbKit
import Testing

@testable import AchromaUI

@MainActor
struct EffectDotTests {
    /// The effect rows are buttons. A click that lands on the dot must reach the row's button, not stop at the dot.
    @Test func aClickOnADotGoesToItsRow() {
        let view = DotView()
        #expect(view.hitTest(NSPoint(x: 5, y: 5)) == nil, "the dot took the click its effect button should get")
    }

}
