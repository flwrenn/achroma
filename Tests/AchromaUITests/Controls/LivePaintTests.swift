import AppKit
import BulbKit
import SwiftUI
import Testing

@testable import AchromaUI

/// While an effect plays, the colored part of a control is an AppKit view that lets clicks through. The control around
/// it must still take them.
@MainActor
struct LivePaintTests {
    nonisolated static let looks = [nil, RunningEffect(effect: .candle)].map { effect in
        LightLook(
            state: LightState(
                isOn: true, brightness: Brightness(percent: 50), color: .white(Mireds(kelvin: 2700)), effect: effect))
    }

    /// Clicks `view` as the window server would, through its window. The middle, unless `offset` moves the click.
    func click(_ view: some View, size: CGSize, offset: CGSize = .zero) {
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        // Far to the left of any display. A window that is never ordered in drops the events.
        let window = NSWindow(
            contentRect: CGRect(origin: CGPoint(x: -5000, y: 0), size: size), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: .now + 0.1)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = NSEvent.mouseEvent(
                with: type,
                location: CGPoint(x: size.width / 2 + offset.width, y: size.height / 2 + offset.height),
                modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1)
            NSApplication.shared.sendEvent(event!)
            RunLoop.main.run(until: .now + 0.05)
        }
    }

    @Test(arguments: looks) func theOrbTakesAClick(look: LightLook) {
        var clicks = 0
        click(Orb(look: look, size: 132, name: "Lamp") { clicks += 1 }, size: CGSize(width: 200, height: 200))
        #expect(clicks == 1)
    }

    /// The orb's shadows reach far past it, over the controls below.
    @Test(arguments: looks, [CGSize(width: 62, height: 62), CGSize(width: 0, height: -80)])
    func aClickBesideTheOrbIsNotTheOrbs(look: LightLook, offset: CGSize) {
        var clicks = 0
        click(
            Orb(look: look, size: 132, name: "Lamp") { clicks += 1 }, size: CGSize(width: 300, height: 300),
            offset: offset)
        #expect(clicks == 0)
    }

    /// The colored track left of the thumb, and a corner outside the capsule.
    @Test(arguments: looks, [(CGSize(width: -12, height: 0), 1), (CGSize(width: -18, height: 10), 0)])
    func thePowerSwitchTakesClicksOnItsCapsule(look: LightLook, spot: (offset: CGSize, clicks: Int)) {
        var clicks = 0
        click(
            PowerSwitch(isOn: true, look: look) { clicks += 1 }, size: CGSize(width: 60, height: 40),
            offset: spot.offset)
        #expect(clicks == spot.clicks)
    }

    /// The window's header lines up its title and status by their text, and the status starts with a live dot.
    @Test func anEffectDoesNotMoveTheStatusLine() {
        let heights = Self.looks.map { look in
            NSHostingView(
                rootView: HStack(alignment: .firstTextBaseline) {
                    Text("Lamp").font(.system(size: 20))
                    StatusLabel(text: "Connected", tone: .live, look: look)
                }
            ).fittingSize.height
        }
        #expect(heights[0] == heights[1])
    }
}
