import BulbKit
import Foundation
import Testing

@testable import AchromaUI

/// All lights selected, with members in every mix of connections.
struct GroupPresentationTests {
    let state = LightState(isOn: true, brightness: Brightness(raw: 125)!, color: .white(Mireds(288)!))

    func all(_ connections: [Connection], displayed: LightState?) -> Presentation {
        let names = ["Desk lamp", "Bedside", "Shelf"]
        let members = zip(names, connections).map { Presentation.Member(name: $0, connection: $1) }
        return Presentation(bluetooth: .on, target: .init(id: .all, members: members, displayed: displayed))
    }

    func all(_ connections: Connection...) -> Presentation { all(connections, displayed: state) }

    @Test func everyLightConnectedIsLiveAndQuiet() {
        let shown = all(.connected, .connected, .connected)
        #expect(shown.name == "All lights")
        #expect(shown.status == "3 lights connected")
        #expect(shown.tone == .live)
        #expect(shown.stage == .controls(state))
        #expect(shown.isQuiet)
        #expect(shown.alert == nil)
        #expect(shown.pairingHint == nil)
    }

    @Test func aLightStillConnectingIsPendingAndCountsTheOnesConnected() {
        let shown = all(.connected, .connecting, .connected)
        #expect(shown.status == "2 of 3 connected")
        #expect(shown.tone == .pending)
        #expect(!shown.isQuiet)
        #expect(shown.alert == nil)
        #expect(all(.waitingForBluetooth, .connecting, .connected).status == "1 of 3 connected")
    }

    @Test func anUnreachableLightIsAProblemAndTheAlertNamesIt() {
        let shown = all(.connected, .unreachable, .connected)
        #expect(shown.status == "2 of 3 connected")
        #expect(shown.tone == .problem)
        #expect(shown.stage == .controls(state), "one light dropping took the controls away")
        #expect(shown.alert == "Can't reach Bedside. Close the Hue app on your phone and try again.")
        #expect(
            all(.unreachable, .connected, .unreachable).alert
                == "Can't reach Desk lamp and Shelf. Close the Hue app on your phone and try again.")
    }

    @Test func aProblemOutweighsALightStillConnecting() {
        #expect(all(.connecting, .unreachable, .connected).tone == .problem)
        #expect(all(.connecting, .needsPairing, .connected).tone == .problem)
    }

    @Test func aLightThatNeedsPairingGetsALineSayingToChooseIt() {
        let shown = all(.connected, .needsPairing, .connected)
        #expect(shown.status == "2 of 3 connected")
        #expect(shown.tone == .problem)
        #expect(shown.pairingHint == "Bedside isn't paired. Choose it to pair it.")
        #expect(shown.alert == nil, "offered Try again for a light that needs pairing, not reaching")
        #expect(
            all(.needsPairing, .connected, .needsPairing).pairingHint
                == "Desk lamp and Shelf aren't paired. Choose one to pair it.")
    }

    @Test func theAlertComesFirstAndThePairingLineWaitsForItToClear() {
        let shown = all(.unreachable, .needsPairing, .connected)
        #expect(shown.alert == "Can't reach Desk lamp. Close the Hue app on your phone and try again.")
        #expect(shown.pairingHint == nil, "two lines above the controls push them out of the window")
        #expect(shown.status == "1 of 3 connected")
    }

    func all(_ members: Presentation.Member...) -> Presentation {
        Presentation(bluetooth: .on, target: .init(id: .all, members: members, displayed: state))
    }

    @Test func oneLightNotYetReportingLeavesTheGroupsControlsBlank() {
        let shown = all(
            .init(name: "Desk lamp", connection: .connected),
            .init(name: "Bedside", connection: .connecting, isUnconfirmed: true))
        #expect(shown.readout == .reading)
        #expect(shown.controlled == nil, "drew a state that counts a lamp from before the release")
        #expect(shown.hasControls)
        #expect(shown.stage == .controls(state), "the controls left the screen while a light reconnected")

        let confirmed = all(.connected, .connected, .connected)
        #expect(confirmed.readout == .known)
        #expect(confirmed.controlled == state)
    }

    @Test func aLightStillReadingOutweighsASilentOne() {
        let shown = all(
            .init(name: "Desk lamp", connection: .noReport, isUnconfirmed: true),
            .init(name: "Bedside", connection: .connecting, isUnconfirmed: true))
        #expect(shown.readout == .reading)
        #expect(shown.controlled == nil)
    }

    @Test func aSilentLightLeavesTheOthersDrawnAndTheAlertNamesIt() {
        let shown = all(
            .init(name: "Desk lamp", connection: .connected),
            .init(name: "Bedside", connection: .noReport, isUnconfirmed: true))
        #expect(shown.readout == .known, "one silent lamp blanked the lamps that answered")
        #expect(shown.controlled == state)
        #expect(shown.alert == "No state received from Bedside.")
    }

    @Test func releasedLightsAreReadyAndQuiet() {
        let shown = all(.idle, .idle, .idle)
        #expect(shown.status == "Ready over Bluetooth")
        #expect(shown.tone == .live)
        #expect(shown.isQuiet)
        #expect(all(.idle, .connected, .idle).tone == .live)
    }

    @Test func withNoStateYetTheStageSaysWhatIsInTheWay() {
        #expect(all([.connecting, .unreachable, .needsPairing], displayed: nil).stage == .message(.connecting))
        #expect(all([.connected, .connected, .connected], displayed: nil).stage == .message(.connecting))
        #expect(all([.unreachable, .unreachable, .needsPairing], displayed: nil).stage == .message(.unreachable))
        let silent = all([.noReport, .needsPairing], displayed: nil)
        #expect(silent.stage == .message(.unreachable))
        #expect(silent.alert == "No state received from Desk lamp.")
        #expect(all([.needsPairing, .needsPairing, .needsPairing], displayed: nil).stage == .message(.unpaired))
    }

    @Test func onlyAMessageAboutTheTargetLeavesOtherLightsWorthOffering() {
        let aboutTarget: [Presentation.Message] = [.connecting, .needsPairing, .unreachable, .unpaired]
        let aboutBluetooth: [Presentation.Message] = [
            .bluetoothOff, .unauthorized, .bluetoothStarting, .awaitingPermission,
        ]
        #expect(aboutTarget.allSatisfy { $0.concernsTarget })
        #expect(!aboutBluetooth.contains { $0.concernsTarget })
    }

    @Test func bluetoothBeingOffComesBeforeTheLights() {
        let members = [
            Presentation.Member(name: "Desk lamp", connection: .waitingForBluetooth),
            .init(name: "Shelf", connection: .waitingForBluetooth),
        ]
        let shown = Presentation(bluetooth: .off, target: .init(id: .all, members: members, displayed: state))
        #expect(shown.status == "Bluetooth is off")
        #expect(shown.tone == .problem)
        #expect(shown.stage == .message(.bluetoothOff))
    }
}

/// One light selected: what the single-light app showed.
struct PanelRowTests {
    @Test func aRowOffersNoSwitchOnlyWhenNoMemberCanTakeAPowerChange() {
        #expect(Presentation.rowBlock([.needsPairing]) == "Not paired")
        #expect(Presentation.rowBlock([.needsPairing, .needsPairing]) == "Not paired")
        #expect(Presentation.rowBlock([.needsPairing, .connected]) == nil)
        for connection in [Connection.connected, .connecting, .idle, .unreachable, .waitingForBluetooth] {
            #expect(Presentation.rowBlock([connection]) == nil)
        }
    }
}

struct LightPresentationTests {
    let state = LightState(isOn: true, brightness: Brightness(raw: 125)!, color: .white(Mireds(288)!))

    func light(_ connection: Connection, displayed: LightState?, name: String? = "Desk lamp") -> Presentation {
        Presentation(
            bluetooth: .on,
            target: .init(
                id: .light(BulbID(UUID())), members: [.init(name: name, connection: connection)], displayed: displayed))
    }

    @Test func aConnectedLightIsLiveAndQuietUnderItsName() {
        let shown = light(.connected, displayed: state)
        #expect(shown.name == "Desk lamp")
        #expect(shown.status == "Connected over Bluetooth")
        #expect(shown.tone == .live)
        #expect(shown.stage == .controls(state))
        #expect(shown.isQuiet)
        #expect(light(.connected, displayed: state, name: nil).name == "Your light")
    }

    @Test func anUnreachableLightKeepsItsLastStateUnderAnAlert() {
        let shown = light(.unreachable, displayed: state)
        #expect(shown.status == "Can't reach Desk lamp")
        #expect(shown.tone == .problem)
        #expect(shown.stage == .controls(state))
        #expect(shown.alert == "Can't reach Desk lamp. Close the Hue app on your phone and try again.")
        #expect(light(.unreachable, displayed: nil).stage == .message(.unreachable))
        #expect(light(.unreachable, displayed: nil).controlled == nil)
    }

    @Test func aSilentLightOffersRetryEvenBeforeItsFirstState() {
        let shown = light(.noReport, displayed: nil)
        #expect(shown.stage == .message(.unreachable))
        #expect(shown.alert == "No state received from Desk lamp.")
        #expect(shown.tone == .problem)
        #expect(!shown.isQuiet)
        #expect(!shown.hasControls)
        #expect(Presentation.rowStatus(.noReport, state, .known) == "No response")
    }

    func reopened(_ connection: Connection, adding: Bool = false) -> Presentation {
        Presentation(
            bluetooth: .on,
            target: .init(
                id: .light(BulbID(UUID())),
                members: [.init(name: "Desk lamp", connection: connection, isUnconfirmed: true)], displayed: state),
            adding: adding)
    }

    /// Reopening the panel after the idle release: the phone may have switched the lamp since, so the state from
    /// before the release must not be drawn, lit or dark, until the bulb reports.
    @Test(arguments: [Connection.connecting, .connected, .idle, .noReport])
    func aReopenedLightDrawsNoStateUntilItReports(_ connection: Connection) {
        #expect(reopened(connection).controlled == nil, "drew the state from before the release as the bulb's")
    }

    @Test(arguments: [Connection.connecting, .connected, .idle])
    func aReopenedLightIsReadUntilItReportsWithItsControlsLaidOutBlank(_ connection: Connection) {
        let shown = reopened(connection)
        #expect(shown.readout == .reading)
        #expect(shown.stage == .controls(state), "the controls left the screen while reconnecting")
        #expect(shown.hasControls)
        #expect(shown.alert == nil)
    }

    @Test func aReopenedLightThatSendsNoStateStaysBlankUnderTheAlert() {
        let shown = reopened(.noReport)
        #expect(shown.readout == .unanswered)
        #expect(shown.stage == .controls(state))
        #expect(shown.controlled == nil)
        #expect(shown.alert == "No state received from Desk lamp.")
        #expect(shown.tone == .problem)
    }

    @Test func aConfirmedLightDrawsItsState() {
        let shown = light(.connected, displayed: state)
        #expect(shown.readout == .known)
        #expect(shown.controlled == state)
        #expect(shown.hasControls)
    }

    @Test func theStatusDotWaitsForTheReportRatherThanTakeTheOldColor() {
        #expect(reopened(.connected).tone == .pending, "lit the status dot in the color of the old state")
        #expect(reopened(.idle).tone == .pending)
        #expect(reopened(.idle).isQuiet, "the panel's status line came up for a moment on every reopen")
        #expect(light(.connected, displayed: state).tone == .live)
    }

    @Test func addingALightWhileTheOldOneReconnectsKeepsTheScenesSidebarLaidOutBlank() {
        let shown = reopened(.connecting, adding: true)
        #expect(shown.stage == .add)
        #expect(shown.hasControls, "the scenes sidebar emptied behind the chooser")
        #expect(shown.controlled == nil)
    }

    @Test func voiceOverHearsThatABlankValueIsNotKnown() {
        #expect(Describe.value("On", .known) == "On")
        #expect(Describe.value("On", .reading) == "Checking the light", "read out the state from before the release")
        #expect(Describe.value("On", .unanswered) == "Unknown")
        #expect(Describe.powerAction("Desk lamp", isOn: true, .known) == "Turn Desk lamp off")
        #expect(
            Describe.powerAction("Desk lamp", isOn: true, .reading) == "Switch Desk lamp on or off",
            "promised to turn off a lamp whose state is not known")
    }

    @Test func aLightThatNeedsPairingShowsThePairingStepsAndNoHint() {
        let shown = light(.needsPairing, displayed: state)
        #expect(shown.status == "Not paired")
        #expect(shown.stage == .message(.needsPairing))
        #expect(shown.pairingHint == nil)
    }

    @Test func addingALightTakesTheStageOnceBluetoothIsOnAndKeepsTheHeader() {
        let target = Presentation.Target(
            id: .light(BulbID(UUID())), members: [.init(name: "Desk lamp", connection: .connected)], displayed: state)
        let shown = Presentation(bluetooth: .on, target: target, adding: true)
        #expect(shown.stage == .add)
        #expect(shown.controlled == state, "the scenes sidebar lost the light behind the chooser")
        #expect(shown.name == "Desk lamp")
        #expect(shown.status == "Connected over Bluetooth")

        #expect(Presentation(bluetooth: .off, target: target, adding: true).stage == .message(.bluetoothOff))
        #expect(
            Presentation(bluetooth: .on, target: nil, adding: true).stage == .choose,
            "with no light yet there is nothing to go back to")
    }

    @Test func noLightAtAllAsksToChooseOne() {
        let shown = Presentation(bluetooth: .on, target: nil)
        #expect(shown.name == "Your light")
        #expect(shown.status == "Looking for lights")
        #expect(shown.stage == .choose)
    }
}

/// One light's readout, which each row of the panel and the lights sidebar shows on its own.
struct ReadoutTests {
    @Test(arguments: [
        Connection.waitingForBluetooth, .connecting, .connected, .noReport, .needsPairing, .unreachable, .idle,
    ])
    func aStateConfirmedOnThisConnectionIsDrawn(_ connection: Connection) {
        #expect(Readout(connection, isUnconfirmed: false) == .known)
    }

    /// `Light` never reports a light that needs pairing or is out of reach as unconfirmed: its row says so instead.
    @Test(arguments: [
        (Connection.waitingForBluetooth, Readout.reading), (.connecting, .reading), (.connected, .reading),
        (.idle, .reading), (.noReport, .unanswered), (.needsPairing, .reading), (.unreachable, .reading),
    ])
    func aStateFromBeforeThisConnectionIsNotDrawn(_ connection: Connection, _ readout: Readout) {
        #expect(Readout(connection, isUnconfirmed: true) == readout)
    }
}
