import Testing

@testable import AchromaUI

@MainActor
struct PresenceTests {
    @MainActor
    final class Calls {
        var inUse: [Bool] = []
        var discovering: [Bool] = []
    }

    let calls = Calls()
    let presence: Presence

    init() {
        let calls = calls
        presence = Presence(setInUse: { calls.inUse.append($0) }, setDiscovering: { calls.discovering.append($0) })
    }

    @Test func theStoreIsInUseWhileTheWindowOrThePanelIsOnScreen() {
        presence.windowVisible = true
        presence.panelVisible = true
        presence.windowVisible = false
        presence.panelVisible = false
        #expect(calls.inUse == [false, true, false])
    }

    @Test func bulbsAreLookedForOnlyWhileTheWindowShowsTheChooser() {
        presence.windowVisible = true
        #expect(calls.discovering.isEmpty)

        presence.addingLight = true
        #expect(calls.discovering == [true])
        presence.addingLight = false
        #expect(calls.discovering == [true, false])
    }

    @Test func closingTheWindowWithTheChooserOpenStopsLookingAndReopeningResumes() {
        presence.windowVisible = true
        presence.addingLight = true
        presence.windowVisible = false
        #expect(calls.discovering == [true, false], "the store kept scanning for a chooser nobody sees")

        presence.panelVisible = true
        #expect(calls.discovering == [true, false], "the panel has no chooser")
        presence.windowVisible = true
        #expect(calls.discovering == [true, false, true])
    }
}
