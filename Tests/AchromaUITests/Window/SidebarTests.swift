import BulbKit
import CoreGraphics
import Testing

@testable import AchromaUI

struct SidebarFrameTests {
    let screen = CGRect(x: 0, y: 0, width: 1512, height: 944)
    let window = CGRect(x: 400, y: 150, width: 680, height: 652)

    @Test func theLightsSidebarGrowsTheWindowOnItsLeftEdge() {
        let open = Sidebar.lights.frame(from: window, opening: true, within: screen)
        #expect(open == CGRect(x: 210, y: 150, width: 870, height: 652))
        #expect(open.maxX == window.maxX, "the controls moved")
        #expect(Sidebar.lights.frame(from: open, opening: false, within: screen) == window)
    }

    @Test func theScenesSidebarGrowsTheWindowOnItsRightEdge() {
        let closed = Sidebar.scenes.frame(from: window, opening: false, within: screen)
        #expect(closed == CGRect(x: 400, y: 150, width: 420, height: 652))
        #expect(Sidebar.scenes.frame(from: closed, opening: true, within: screen) == window)
    }

    @Test func aWindowThatWouldLeaveTheScreenMovesBackOntoIt() {
        let nearLeft = CGRect(x: 100, y: 150, width: 680, height: 652)
        #expect(Sidebar.lights.frame(from: nearLeft, opening: true, within: screen).minX == 0)

        let nearRight = CGRect(x: 1000, y: 150, width: 420, height: 652)
        #expect(Sidebar.scenes.frame(from: nearRight, opening: true, within: screen).maxX == 1512)

        // Wider than the screen, it keeps the edge the controls sit against.
        let narrow = CGRect(x: 0, y: 0, width: 800, height: 944)
        let wide = CGRect(x: 50, y: 150, width: 700, height: 652)
        #expect(Sidebar.lights.frame(from: wide, opening: true, within: narrow).maxX == 800)
        #expect(Sidebar.scenes.frame(from: wide, opening: true, within: narrow).minX == 0)
    }

    @Test func withNoScreenTheWindowOnlyChangesWidth() {
        #expect(Sidebar.scenes.frame(from: window, opening: false, within: nil).width == 420)
    }
}

struct LightsSidebarDefaultTests {
    @Test func staysClosedForOneLightAndOpensOnceThereIsASecond() {
        #expect(!Sidebar.lightsOpenUnasked(lights: 0))
        #expect(!Sidebar.lightsOpenUnasked(lights: 1))
        #expect(Sidebar.lightsOpenUnasked(lights: 2))
    }
}

struct LightRowStatusTests {
    let on = LightState(isOn: true, brightness: Brightness(percent: 49), color: .white(Mireds(288)!))

    @Test func aConnectedLightShowsItsBrightnessOrThatItIsOff() {
        var off = on
        off.isOn = false
        #expect(Presentation.rowStatus(.connected, on, .known) == "49%")
        #expect(Presentation.rowStatus(.connected, off, .known) == "Off")
    }

    @Test func aLightNotYetReportedOnThisConnectionShowsNoStateUntilItDoes() {
        #expect(Presentation.rowStatus(.idle, on, .reading) == "Connecting", "drew the state from before the release")
        #expect(Presentation.rowStatus(.connected, on, .reading) == "Connecting")
        #expect(Presentation.rowStatus(.noReport, on, .unanswered) == "No response")
        #expect(Presentation.allRowStatus(on: 2, .known) == "2 on")
        #expect(Presentation.allRowStatus(on: 2, .reading) == "Connecting", "counted lamps from before the release")
    }

    @Test func aLightThatCannotBeControlledSaysWhy() {
        #expect(Presentation.rowStatus(.connecting, on, .known) == "Connecting")
        #expect(Presentation.rowStatus(.connected, nil, .known) == "Connecting")
        #expect(Presentation.rowStatus(.unreachable, on, .known) == "Can't reach")
        #expect(Presentation.rowStatus(.needsPairing, nil, .known) == "Not paired")
        #expect(Presentation.rowStatus(.waitingForBluetooth, on, .known) == "")
    }
}
