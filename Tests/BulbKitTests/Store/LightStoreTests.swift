import Foundation
import Testing

@testable import BulbKit

@MainActor
final class FakeLink: BulbLink {
    let events: AsyncStream<LinkEvent>
    private let continuation: AsyncStream<LinkEvent>.Continuation
    var stateToRead = hex("01010102017d03022001")
    private var sent: [(bulb: BulbID, data: Data)] = []
    private(set) var connects: [BulbID] = []
    private(set) var disconnects: [BulbID] = []
    private(set) var scanning = false
    /// Each start of a scan. By CoreBluetooth's documented default a scan reports a bulb once.
    private(set) var scanStarts = 0
    private var writeWaiters: [(bulb: BulbID, continuation: CheckedContinuation<Void, any Error>)] = []
    private var ready: Set<BulbID> = []
    private var tokens: [BulbID: Int] = [:]
    private var closed: [BulbID: Int] = [:]
    private var powered = false

    init() { (events, continuation) = AsyncStream.makeStream() }

    func start() {}
    func connect(_ bulb: BulbID) -> Int {
        connects.append(bulb)
        tokens[bulb] = connects.count
        if !powered { send(.disconnected(bulb, .unreachable)) }
        return connects.count
    }
    /// As `CoreBluetoothLink.end` does, a requested disconnect ends the session at once.
    func disconnect(_ bulb: BulbID) {
        disconnects.append(bulb)
        ready.remove(bulb)
        closed[bulb] = tokens[bulb]
    }
    func isReady(_ bulb: BulbID) -> Bool { ready.contains(bulb) }
    func setScanning(_ wanted: Bool) {
        if wanted, !scanning { scanStarts += 1 }
        scanning = wanted
    }
    var readFailure: LinkError?
    private(set) var reads = 0
    /// Keeps reads waiting for `answerRead`, across a disconnect, as a reply that arrives late would.
    var holdsReads = false
    private var heldReads: [CheckedContinuation<Data, any Error>] = []
    var readsWaiting: Int { heldReads.count }
    func readState(of bulb: BulbID) async throws -> Data {
        reads += 1
        if let readFailure { throw readFailure }
        if holdsReads { return try await withCheckedThrowingContinuation { heldReads.append($0) } }
        return stateToRead
    }

    /// Answers the oldest read still waiting.
    func answerRead(_ data: Data) { heldReads.removeFirst().resume(returning: data) }

    func write(_ data: Data, to bulb: BulbID) async throws {
        guard ready.contains(bulb) else { throw LinkError.unreachable }
        sent.append((bulb, data))
        try await withCheckedThrowingContinuation { writeWaiters.append((bulb, $0)) }
    }

    /// Every write in the order it was sent, whichever bulb it went to.
    var writes: [Data] { sent.map(\.data) }
    func writes(to bulb: BulbID) -> [Data] { sent.filter { $0.bulb == bulb }.map(\.data) }

    var writesWaiting: Int { writeWaiters.count }
    func writesWaiting(to bulb: BulbID) -> Int { writeWaiters.count { $0.bulb == bulb } }

    /// Answers the oldest write still waiting, or the oldest one to `bulb`.
    func completeWrite(to bulb: BulbID? = nil, throwing error: LinkError? = nil) {
        guard let index = writeWaiters.firstIndex(where: { bulb == nil || $0.bulb == bulb }) else {
            Issue.record("no write is waiting")
            return
        }
        let waiter = writeWaiters.remove(at: index).continuation
        if let error { waiter.resume(throwing: error) } else { waiter.resume() }
    }

    enum Event {
        case bluetooth(BluetoothAvailability)
        case discovered(BulbID, name: String, rssi: Int)
        case session(BulbID, SessionEvent)

        static func connected(_ id: BulbID) -> Self { .session(id, .connected) }
        static func state(_ id: BulbID, _ data: Data) -> Self { .session(id, .state(data)) }
        static func disconnected(_ id: BulbID, _ error: LinkError?) -> Self { .session(id, .disconnected(error)) }
    }

    func send(_ event: Event) {
        switch event {
        case let .bluetooth(availability): powered = availability == .on
        case let .session(id, .connected): ready.insert(id)
        case .session(_, .disconnected(nil)): return deliverLate(event)
        case let .session(id, .disconnected):
            ready.remove(id)
            closed[id] = tokens[id]
        default: break
        }
        emit(event, tokens: tokens)
    }

    /// An event the link sent before what the test did since, still on its way: it changes nothing in the link.
    func deliverLate(_ event: Event) { emit(event, tokens: closed) }

    private func emit(_ event: Event, tokens: [BulbID: Int]) {
        switch event {
        case let .bluetooth(value): continuation.yield(.bluetooth(value))
        case let .discovered(id, name, rssi): continuation.yield(.discovered(id, name: name, rssi: rssi))
        case let .session(id, value):
            guard let token = tokens[id] else {
                Issue.record("no session for \(event)")
                return
            }
            continuation.yield(.session(id, token: token, value))
        }
    }

    /// What `CoreBluetoothLink.end` does when a bulb's link dies: fails its write in flight as unreachable, then
    /// reports the drop with its reason.
    func drop(_ bulb: BulbID, _ error: LinkError) {
        ready.remove(bulb)
        while writesWaiting(to: bulb) > 0 { completeWrite(to: bulb, throwing: .unreachable) }
        send(.disconnected(bulb, error))
    }

    func failRetryOnSight(of light: Light) async {
        drop(light.id, .unreachable)
        await eventually { light.connection == .unreachable }
        send(.discovered(light.id, name: "Lamp", rssi: -60))
        await eventually { light.connection == .connecting }
        drop(light.id, .unreachable)
        await eventually { light.connection == .unreachable }
    }
}

/// Stands in for `Task.sleep` so tests decide when a timer fires.
@MainActor
final class ManualSleeper {
    private var waiting: [(duration: Duration, continuation: CheckedContinuation<Void, Never>)] = []

    func sleep(_ duration: Duration) async {
        guard !Task.isCancelled else { return }
        await withCheckedContinuation { waiting.append((duration, $0)) }
    }

    func isWaiting(for duration: Duration) -> Bool { waiting.contains { $0.duration == duration } }

    func waitingCount(for duration: Duration) -> Int { waiting.count { $0.duration == duration } }

    /// Capture this group before another timer with the same delay starts later.
    func takeTimers(for duration: Duration) -> () -> Void {
        let due = waiting.filter { $0.duration == duration }
        waiting.removeAll { $0.duration == duration }
        return { for entry in due { entry.continuation.resume() } }
    }

    func fire(_ duration: Duration) { takeTimers(for: duration)() }
}

@MainActor
func eventually(_ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async {
    for _ in 0..<1000 {
        if condition() { return }
        await Task.yield()
    }
    Issue.record("condition never became true", sourceLocation: sourceLocation)
}

@MainActor
struct LightStoreTests {
    let bulb = BulbID(UUID())
    let link = FakeLink()
    let sleeper = ManualSleeper()
    let store: LightStore
    let light: Light

    init() async {
        let sleeper = sleeper
        let store = LightStore(link: link, defaults: nil, sleep: { await sleeper.sleep($0) })
        link.send(.bluetooth(.on))
        await eventually { store.bluetooth == .on }
        let light = store.add(bulb)
        link.send(.connected(bulb))
        await eventually { light.reported != nil }
        self.store = store
        self.light = light
    }

    /// Brightness 125, white 288 mireds, as the fake link reads on connect.
    func notify(brightness: UInt8) {
        link.send(.state(bulb, Data([1, 1, 1, 2, 1, brightness, 3, 2, 0x20, 0x01])))
    }

    @Test func connectsAndReadsState() {
        #expect(link.connects == [bulb])
        #expect(light.connection == .connected)
        #expect(
            light.displayed == LightState(isOn: true, brightness: Brightness(raw: 125)!, color: .white(Mireds(288)!)))
    }

    @Test func intentsDuringAWriteCoalesceIntoOneFollowUp() async {
        light.setBrightness(Brightness(raw: 10)!)
        await eventually { link.writesWaiting == 1 }
        for raw: UInt8 in [20, 30, 35] { light.setBrightness(Brightness(raw: raw)!) }
        light.setColor(.white(Mireds(250)!))
        light.setBrightness(Brightness(raw: 40)!)
        #expect(link.writes == [hex("02010a")])

        link.completeWrite()
        await eventually { link.writesWaiting == 1 && link.writes.count == 2 }
        // brightness 40 (0x28), white 250 mireds (0x00fa)
        #expect(link.writes.last == hex("0201280302fa00"))

        link.completeWrite()
        await eventually { light.isSettled || sleeper.isWaiting(for: .seconds(2)) }
        for _ in 0..<50 { await Task.yield() }
        #expect(link.writes.count == 2)
    }

    @Test func intermediateFadeNotificationDoesNotMoveDisplayed() async {
        light.setBrightness(Brightness(raw: 48)!)
        await eventually { link.writesWaiting == 1 }
        link.completeWrite()
        notify(brightness: 0x4a)
        await eventually { light.reported?.brightness.raw == 0x4a }
        #expect(light.displayed?.brightness.raw == 48)

        notify(brightness: 0x30)
        await eventually { light.reported?.brightness.raw == 0x30 }
        #expect(light.isSettled)

        // The target is gone, so a change made elsewhere shows up immediately.
        notify(brightness: 0x69)
        await eventually { light.reported?.brightness.raw == 0x69 }
        #expect(light.displayed?.brightness.raw == 0x69)
    }

    @Test func fadePassingAQueuedValueDoesNotConfirmIt() async {
        // Brightness 48 is on its way; the drag has already moved on to 93, which waits for that write.
        light.setBrightness(Brightness(raw: 48)!)
        await eventually { link.writesWaiting == 1 }
        light.setBrightness(Brightness(raw: 93)!)

        // The fade toward 48 passes 93 and then 62. Neither may move the slider off 93: 93 has not been sent.
        notify(brightness: 93)
        await eventually { light.reported?.brightness.raw == 93 }
        notify(brightness: 62)
        await eventually { light.reported?.brightness.raw == 62 }
        #expect(light.displayed?.brightness.raw == 93)
    }

    @Test func fadePassingAnUnacknowledgedValueDoesNotConfirmIt() async {
        light.setBrightness(Brightness(raw: 48)!)
        await eventually { link.writesWaiting == 1 }
        light.setBrightness(Brightness(raw: 93)!)
        link.completeWrite()
        // 93 is now on its way, but the bulb has not acknowledged it and is still fading toward 48.
        await eventually { link.writesWaiting == 1 && link.writes.count == 2 }

        notify(brightness: 93)
        await eventually { light.reported?.brightness.raw == 93 }
        notify(brightness: 62)
        await eventually { light.reported?.brightness.raw == 62 }
        #expect(light.displayed?.brightness.raw == 93)
    }

    @Test func returningToTheReportedValueWaitsForTheBulbToConfirmIt() async {
        // Measured on the bulb: both acknowledgements arrive before any notification, so when the return to 125 is
        // acknowledged the last report still says 125. The bulb then reports a dip and comes back.
        light.setBrightness(Brightness(raw: 65)!)
        await eventually { link.writesWaiting == 1 }
        light.setBrightness(Brightness(raw: 125)!)
        link.completeWrite()
        await eventually { link.writesWaiting == 1 && link.writes.count == 2 }
        link.completeWrite()
        for _ in 0..<50 { await Task.yield() }
        #expect(!light.isSettled, "a report older than the write confirmed it")

        notify(brightness: 116)
        await eventually { light.reported?.brightness.raw == 116 }
        #expect(light.displayed?.brightness.raw == 125)
        notify(brightness: 125)
        await eventually { light.isSettled }
    }

    /// Switches the fake bulb's power and waits for the acknowledgement to be handled. Once per test: the sleeper
    /// keeps a write's timers, so a second call would not wait for its own.
    func switchPower(_ on: Bool) async {
        light.setPower(on)
        await eventually { link.writesWaiting == 1 }
        link.completeWrite()
        await eventually { sleeper.isWaiting(for: .seconds(2)) }
    }

    @Test func powerFadeDoesNotMoveDisplayedBrightness() async {
        // Captured from the LCA012 resting at brightness 102: switched on, it reported 63 and then 102.
        link.send(.state(bulb, hex("0101000201660302c701")))
        await eventually { light.reported?.isOn == false }
        await switchPower(true)
        link.send(.state(bulb, hex("01010102013f0302c701")))
        await eventually { light.reported?.brightness.raw == 63 }
        #expect(light.displayed?.brightness.raw == 102, "the fade to on showed as a brightness change")
        link.send(.state(bulb, hex("0101010201660302c701")))
        await eventually { light.reported?.brightness.raw == 102 }
        #expect(light.isSettled)
    }

    @Test func brightnessHeldThroughAPowerFadeIsReleasedAfterTwoSeconds() async {
        await switchPower(false)
        // The bulb settles on another brightness than the one it had, as when the phone changes it mid-fade.
        link.send(.state(bulb, hex("01010002015003022001")))
        await eventually { light.reported?.brightness.raw == 80 }
        #expect(light.displayed?.brightness.raw == 125)

        sleeper.fire(.seconds(2))
        await eventually { light.displayed?.brightness.raw == 80 }
        #expect(light.isSettled)
    }

    @Test func aFailedPowerWriteKeepsAnAcknowledgedBrightness() async {
        light.setBrightness(Brightness(raw: 48)!)
        await eventually { link.writesWaiting == 1 }
        link.completeWrite()
        await eventually { sleeper.isWaiting(for: .seconds(2)) }
        light.setPower(false)
        await eventually { link.writesWaiting == 1 }
        link.completeWrite(throwing: .other("refused"))
        await eventually { light.lastWriteError != nil }

        notify(brightness: 0x4a)
        await eventually { light.reported?.brightness.raw == 0x4a }
        #expect(light.displayed?.brightness.raw == 48, "the failed power write dropped the brightness on its way")
    }

    @Test func aFailedBrightnessWriteIsNotKeptByAQueuedPowerWrite() async {
        light.setBrightness(Brightness(raw: 48)!)
        await eventually { link.writesWaiting == 1 }
        light.setPower(false)
        link.completeWrite(throwing: .other("refused"))
        await eventually { link.writes.count == 2 }
        #expect(light.displayed?.brightness.raw == 125, "a brightness that never reached the bulb is still shown")
    }

    @Test(arguments: [LinkError.unreachable, .other("CBErrorDomain 0")])
    func intentQueuedBehindAWriteSurvivesTheLinkDying(of error: LinkError) async {
        light.setBrightness(Brightness(raw: 48)!)
        await eventually { link.writesWaiting == 1 }
        light.setBrightness(Brightness(raw: 93)!)

        link.drop(bulb, error)
        await eventually { light.connection == .connecting }
        #expect(light.displayed?.brightness.raw == 93)

        link.send(.connected(bulb))
        await eventually { link.writes.count == 2 }
        #expect(link.writes.last == hex("02015d"))
    }

    @Test func intentQueuedBehindAWriteSurvivesADropReportedBeforeTheWriteFails() async {
        light.setBrightness(Brightness(raw: 48)!)
        await eventually { link.writesWaiting == 1 }
        light.setBrightness(Brightness(raw: 93)!)

        link.send(.disconnected(bulb, .unreachable))
        await eventually { light.connection == .unreachable }
        link.completeWrite(throwing: .unreachable)
        await eventually { light.connection == .connecting }

        link.send(.connected(bulb))
        await eventually { link.writes.count == 2 }
        #expect(link.writes.last == hex("02015d"))
    }

    /// One press with nothing after it. The write it sent is all there is of it, so it must outlive the link too.
    @Test(arguments: [LinkError.unreachable, .other("CBErrorDomain 0")], [true, false])
    func aWriteTheLinkDiesUnderIsSentAgain(drop error: LinkError, writeFailsFirst: Bool) async {
        light.setPower(false)
        await eventually { link.writesWaiting == 1 }

        if writeFailsFirst {
            link.drop(bulb, error)
        } else {
            link.send(.disconnected(bulb, error))
            await eventually { light.connection == .unreachable }
            link.completeWrite(throwing: .unreachable)
        }
        await eventually { light.connection == .connecting }
        #expect(light.displayed?.isOn == false, "the light on screen went back on")

        link.send(.connected(bulb))
        await eventually { link.writes.count == 2 }
        #expect(link.writes.last == hex("010100"))
    }

    @Test func aWriteSentAgainCarriesWhatWasAskedSince() async {
        light.apply(LightScene(name: "Off at 48", patch: ScenePatch(isOn: false, brightness: Brightness(raw: 48))))
        await eventually { link.writesWaiting == 1 }
        light.setBrightness(Brightness(raw: 93)!)

        link.drop(bulb, .unreachable)
        await eventually { light.connection == .connecting }
        link.send(.connected(bulb))
        await eventually { link.writes.count == 2 }
        #expect(link.writes.last == hex("01010002015d"), "not the cut power with the newer brightness")
    }

    /// A bulb that drops at every write would otherwise be connected and dropped for as long as the app is open.
    @Test func aWriteThatIsCutTwiceIsGivenUp() async {
        light.setBrightness(Brightness(raw: 48)!)
        await eventually { link.writesWaiting == 1 }
        link.drop(bulb, .unreachable)
        await eventually { light.connection == .connecting }
        link.send(.connected(bulb))
        await eventually { link.writesWaiting == 1 }

        link.drop(bulb, .unreachable)
        await eventually { light.connection == .unreachable }
        for _ in 0..<50 { await Task.yield() }
        #expect(link.connects.count == 2, "the bulb was connected again for a write it drops at")
        #expect(light.displayed?.brightness.raw == 125, "a brightness that was given up is still shown")
        #expect(light.isSettled)
    }

    @Test(arguments: [true, false])
    func aPressSentWithACutWriteGetsItsOwnSecondTry(pressedBeforeTheDrop: Bool) async {
        light.setBrightness(Brightness(raw: 48)!)
        await eventually { link.writesWaiting == 1 }
        if pressedBeforeTheDrop { light.setPower(false) }
        link.drop(bulb, .unreachable)
        await eventually { light.connection == .connecting }
        if !pressedBeforeTheDrop { light.setPower(false) }
        link.send(.connected(bulb))
        await eventually { link.writesWaiting == 1 }

        link.drop(bulb, .unreachable)
        await eventually { link.connects.count == 3 }
        link.send(.connected(bulb))
        await eventually { link.writes.count == 3 }
        #expect(link.writes.last == hex("010100020130"), "the press was given up at its first cut")
    }

    /// The phone may have changed the light since the app closed, so an old write must not come back over it.
    @Test(arguments: [true, false])
    func aWriteTheIdleReleaseCutsIsNotSentAgain(writeFailsBeforeReopening: Bool) async {
        light.setPower(false)
        await eventually { link.writesWaiting == 1 }
        store.setInUse(false)
        await eventually { sleeper.isWaiting(for: .seconds(30)) }
        sleeper.fire(.seconds(30))
        await eventually { light.connection == .idle }

        if writeFailsBeforeReopening {
            link.completeWrite(throwing: .unreachable)
            await eventually { light.lastWriteError == .unreachable }
        }
        store.setInUse(true)
        link.send(.connected(bulb))
        await eventually { light.connection == .connected }
        if !writeFailsBeforeReopening {
            link.completeWrite(throwing: .unreachable)
            await eventually { light.lastWriteError == .unreachable }
        }
        for _ in 0..<50 { await Task.yield() }
        #expect(link.writes == [hex("010100")])
        #expect(light.displayed?.isOn == true)
    }

    /// The release cuts this write too, but a light that needs pairing does not turn idle with it.
    @Test func aWriteTheIdleReleaseCutsWhilePairingIsNeededIsNotSentAgain() async {
        link.drop(bulb, .unreachable)
        await eventually { light.connection == .unreachable }
        link.readFailure = .notPaired
        light.setPower(false)
        link.send(.connected(bulb))
        await eventually { light.connection == .needsPairing && link.writesWaiting == 1 }
        store.setInUse(false)
        await eventually { sleeper.isWaiting(for: .seconds(30)) }
        sleeper.fire(.seconds(30))
        await eventually { link.disconnects == [bulb] }
        link.completeWrite(throwing: .unreachable)
        await eventually { light.lastWriteError == .unreachable }

        link.readFailure = nil
        store.setInUse(true)
        light.retry()
        link.send(.connected(bulb))
        await eventually { light.connection == .connected && !light.isUnconfirmed }
        #expect(link.writes == [hex("010100")])
    }

    /// What a drop sets off runs as separate tasks, and the idle timer can run between any two of them. The drop cut
    /// this write, so it is kept, and it waits for the app like the rest of the queue.
    @Test(arguments: [true, false])
    func aWriteADropCutIsKeptWhenTheIdleReleaseComesNext(dropIsHandledFirst: Bool) async {
        light.setPower(false)
        await eventually { link.writesWaiting == 1 }
        store.setInUse(false)
        await eventually { sleeper.isWaiting(for: .seconds(30)) }
        if dropIsHandledFirst {
            link.send(.disconnected(bulb, .unreachable))
            await eventually { light.connection == .unreachable }
            sleeper.fire(.seconds(30))
            await eventually { link.disconnects == [bulb] }
            link.completeWrite(throwing: .unreachable)
        } else {
            sleeper.fire(.seconds(30))
            link.drop(bulb, .unreachable)
        }
        await eventually { light.lastWriteError == .unreachable }
        for _ in 0..<50 { await Task.yield() }
        #expect(link.connects == [bulb], "the bulb was taken back from the phone with no window open")

        store.setInUse(true)
        #expect(link.connects == [bulb, bulb])
        link.send(.connected(bulb))
        await eventually { link.writes.count == 2 }
        #expect(link.writes.last == hex("010100"))
    }

    /// A write can still be waiting to fail when a later session is released. What cut it decides whether it goes out
    /// again, not what was released last.
    @Test(arguments: [true, false])
    func aLaterReleaseDoesNotChangeWhatCutAWrite(aDropCutIt: Bool) async {
        light.setPower(false)
        await eventually { link.writesWaiting == 1 }
        if aDropCutIt {
            link.send(.disconnected(bulb, .unreachable))
            await eventually { light.connection == .unreachable }
        } else {
            await release()
        }
        store.setInUse(true)
        light.retry()
        link.send(.connected(bulb))
        await eventually { light.connection == .connected }

        await release()
        store.setInUse(true)
        link.send(.connected(bulb))
        await eventually { light.connection == .connected }
        link.completeWrite(throwing: .unreachable)
        await eventually { light.lastWriteError == .unreachable }
        for _ in 0..<50 { await Task.yield() }
        #expect(link.writes.count == (aDropCutIt ? 2 : 1))
    }

    @Test func aForgottenLightHasNothingLeftToSend() async {
        light.setPower(false)
        await eventually { link.writesWaiting == 1 }
        store.forget(bulb)
        link.completeWrite(throwing: .unreachable)
        await eventually { light.lastWriteError == .unreachable }
        #expect(light.isSettled)
    }

    /// Switched off at the wall and on again, the bulb drops and then advertises. Scanning is on while it is gone, so
    /// seeing it is the sign it is back.
    @Test func aDroppedLightReconnectsWhenTheBulbIsSeenAgain() async {
        link.drop(bulb, .unreachable)
        await eventually { light.connection == .unreachable }
        #expect(link.scanning)

        link.send(.discovered(bulb, name: "Desk lamp", rssi: -60))
        await eventually { light.connection == .connecting }
        #expect(link.connects == [bulb, bulb], "the light stayed unreachable until the user pressed Try again")
        link.send(.connected(bulb))
        await eventually { light.connection == .connected }
        let starts = link.scanStarts
        sleeper.fire(LightStore.rescanDelay)
        for _ in 0..<50 { await Task.yield() }
        #expect(link.scanStarts == starts)
        #expect(!link.scanning)
    }

    /// Before the idle release the scan still runs, so the bulb can be seen with no window or panel open.
    @Test func aLightIsNotReconnectedOnSightWithNothingOnScreen() async {
        link.drop(bulb, .unreachable)
        await eventually { light.connection == .unreachable }
        store.setInUse(false)
        await eventually { sleeper.isWaiting(for: LightStore.defaultIdleDisconnectDelay) }

        link.send(.discovered(bulb, name: "Desk lamp", rssi: -60))
        await eventually { store.discovered.contains { $0.id == bulb } }
        #expect(link.connects == [bulb], "the bulb was taken from the phone with nothing on screen")
    }

    @Test func aBulbSeenWhileConnectingIsLookedForAgainAfterFailure() async {
        link.drop(bulb, .unreachable)
        await eventually { light.connection == .unreachable }
        light.retry()
        link.send(.discovered(bulb, name: "Lamp", rssi: -60))
        await eventually { !store.discovered.isEmpty }
        link.drop(bulb, .unreachable)
        await eventually { light.connection == .unreachable }
        let starts = link.scanStarts
        // Only the rescan: a manual retry holds no wait.
        await eventually { sleeper.waitingCount(for: LightStore.rescanDelay) == 1 }
        sleeper.fire(LightStore.rescanDelay)
        await eventually { link.scanStarts == starts + 1 }
        link.send(.discovered(bulb, name: "Lamp", rssi: -60))
        await eventually { light.connection == .connecting }
    }

    @Test(arguments: [1, 3])
    func failedRetriesShareOneFreshScan(bulbCount: Int) async {
        for _ in 1..<bulbCount {
            let added = store.add(BulbID(UUID()))
            link.send(.connected(added.id))
            await eventually { added.reported != nil }
        }
        for light in store.lights { await link.failRetryOnSight(of: light) }

        // One wait per bulb and the shared rescan.
        await eventually { sleeper.waitingCount(for: LightStore.rescanDelay) == bulbCount + 1 }
        let starts = link.scanStarts
        sleeper.fire(LightStore.rescanDelay)
        await eventually { link.scanStarts > starts }
        #expect(link.scanning)
        for light in store.lights {
            link.send(.discovered(light.id, name: "Desk lamp", rssi: -60))
            await eventually { light.connection == .connecting }
        }
        #expect(link.scanStarts - starts == 1)
    }

    @Test func aRestartedScanWaitsTwentySecondsBeforeTheNext() async {
        link.drop(bulb, .unreachable)
        await eventually { light.connection == .unreachable }
        link.send(.discovered(bulb, name: "Desk lamp", rssi: -60))
        await eventually { light.connection == .connecting }
        let starts = link.scanStarts
        link.send(.disconnected(bulb, .unreachable))
        await eventually { light.connection == .unreachable }
        for _ in 0..<50 { await Task.yield() }
        #expect(link.scanStarts == starts, "a bulb that keeps refusing restarted the scan at every failure")
    }

    /// The bulb connects and drops again before it reports. Each drop starts a fresh scan that reports the bulb at
    /// once, so without a pause per bulb it would reconnect as fast as it fails.
    @Test func aBulbThatKeepsDroppingIsTriedAgainOnlyAfterTwentySeconds() async {
        link.drop(bulb, .unreachable)
        await eventually { light.connection == .unreachable }
        link.send(.discovered(bulb, name: "Desk lamp", rssi: -60))
        await eventually { light.connection == .connecting }
        link.send(.connected(bulb))
        await eventually { light.connection == .connected }
        link.drop(bulb, .unreachable)
        await eventually { light.connection == .unreachable }

        link.send(.discovered(bulb, name: "Desk lamp", rssi: -60))
        for _ in 0..<50 { await Task.yield() }
        #expect(link.connects.count == 2, "a bulb that keeps dropping was reconnected at once, over and over")

        let starts = link.scanStarts
        sleeper.fire(LightStore.rescanDelay)
        await eventually { link.scanStarts > starts }
        link.send(.discovered(bulb, name: "Desk lamp", rssi: -60))
        await eventually { link.connects.count == 3 }
    }

    @Test func noScanIsRestartedWithNothingOnScreen() async {
        link.drop(bulb, .unreachable)
        await eventually { light.connection == .unreachable }
        store.setInUse(false)
        await eventually { sleeper.isWaiting(for: LightStore.defaultIdleDisconnectDelay) }
        let starts = link.scanStarts
        sleeper.fire(LightStore.rescanDelay)
        for _ in 0..<50 { await Task.yield() }
        #expect(link.scanStarts == starts)
    }

    @Test func aFailedRetryDoesNotRestartScanningAfterIdleRelease() async {
        await link.failRetryOnSight(of: light)
        store.setInUse(false)
        await eventually { sleeper.isWaiting(for: LightStore.defaultIdleDisconnectDelay) }
        sleeper.fire(LightStore.defaultIdleDisconnectDelay)
        await eventually { !link.scanning }

        let starts = link.scanStarts
        sleeper.fire(LightStore.rescanDelay)
        for _ in 0..<50 { await Task.yield() }
        #expect(link.scanStarts == starts)
        #expect(!link.scanning)
    }

    /// The bulb refuses the read on an unpaired link and keeps the link up, then drops it later.
    @Test func aLightRefusedForPairingStillNeedsPairingWhenTheBulbDropsTheLink() async {
        link.readFailure = .notPaired
        link.drop(bulb, .unreachable)
        await eventually { light.connection == .unreachable }
        light.retry()
        link.send(.connected(bulb))
        await eventually { light.connection == .needsPairing }

        link.drop(bulb, .unreachable)
        for _ in 0..<50 { await Task.yield() }
        #expect(light.connection == .needsPairing, "the pairing steps turned into Can't reach")
        link.send(.discovered(bulb, name: "Desk lamp", rssi: -60))
        await eventually { store.discovered.contains { $0.id == bulb } }
        #expect(link.connects.count == 2, "macOS would ask to pair again with no press from the user")
    }

    @Test func aNeedsPairingLightIsNotReconnectedOnSight() async {
        link.drop(bulb, .notPaired)
        await eventually { light.connection == .needsPairing }

        link.send(.discovered(bulb, name: "Desk lamp", rssi: -60))
        await eventually { store.discovered.contains { $0.id == bulb } }
        #expect(link.connects == [bulb], "macOS would ask to pair again with no press from the user")
    }

    @Test func bluetoothSwitchedOffMidWriteStillReadsAsBluetoothOff() async {
        light.setBrightness(Brightness(raw: 48)!)
        await eventually { link.writesWaiting == 1 }
        light.setBrightness(Brightness(raw: 93)!)

        link.drop(bulb, .unreachable)
        link.send(.bluetooth(.off))
        await eventually { store.bluetooth == .off }
        for _ in 0..<50 { await Task.yield() }
        #expect(
            light.connection == .waitingForBluetooth,
            "the link's refusal of a reconnect that raced the power-off read as unreachable")

        link.send(.bluetooth(.on))
        await eventually { light.connection == .connecting }
        link.send(.connected(bulb))
        await eventually { link.writes.last == hex("02015d") }
    }

    @Test func targetClearsTwoSecondsAfterItsWriteCompletes() async {
        light.setBrightness(Brightness(raw: 48)!)
        await eventually { link.writesWaiting == 1 }
        #expect(!sleeper.isWaiting(for: .seconds(2)))
        link.completeWrite()
        notify(brightness: 0x4a)
        await eventually { light.reported?.brightness.raw == 0x4a && sleeper.isWaiting(for: .seconds(2)) }
        #expect(light.displayed?.brightness.raw == 48)

        sleeper.fire(.seconds(2))
        await eventually { light.displayed?.brightness.raw == 0x4a }
        #expect(light.isSettled)
    }

    @Test func newerIntentOutlivesTheOlderTimeout() async {
        light.setBrightness(Brightness(raw: 48)!)
        await eventually { link.writesWaiting == 1 }
        link.completeWrite()
        await eventually { sleeper.isWaiting(for: .seconds(2)) }
        light.setBrightness(Brightness(raw: 60)!)
        await eventually { link.writesWaiting == 1 }
        sleeper.fire(.seconds(2))
        for _ in 0..<50 { await Task.yield() }
        #expect(light.displayed?.brightness.raw == 60)
    }

    @Test func settingAColorDropsTheRunningEffectAtOnce() async {
        link.send(.state(bulb, hex("0101010201440404427e3d6a060101080180")))
        await eventually { light.reported?.effect != nil }
        light.setColor(.white(Mireds(288)!))
        #expect(light.displayed?.effect == nil)
        #expect(light.displayed?.color == .white(Mireds(288)!))
    }

    @Test func notPairedWriteFailureAsksForPairing() async {
        light.setPower(false)
        await eventually { link.writesWaiting == 1 }
        link.completeWrite(throwing: .notPaired)
        await eventually { light.connection == .needsPairing }
        #expect(light.lastWriteError == .notPaired)
        #expect(light.displayed?.isOn == true)
    }

    @Test func aLaterSuccessfulWriteClearsTheWriteError() async {
        light.setBrightness(Brightness(raw: 48)!)
        await eventually { link.writesWaiting == 1 }
        link.completeWrite(throwing: .other("refused"))
        await eventually { light.lastWriteError == .other("refused") }

        light.setBrightness(Brightness(raw: 93)!)
        await eventually { link.writesWaiting == 1 }
        link.completeWrite()
        await eventually { light.lastWriteError == nil }
    }

    @Test(arguments: [true, false])
    func notPairedDisconnectAsksForPairing(afterRelease: Bool) async {
        if afterRelease {
            store.setInUse(false)
            await eventually { sleeper.isWaiting(for: .seconds(30)) }
            sleeper.fire(.seconds(30))
            await eventually { light.connection == .idle }
        }
        link.send(.disconnected(bulb, .notPaired))
        await eventually { light.connection == .needsPairing }
    }

    @Test func idleDisconnectReleasesTheBulbAndTheNextIntentReconnects() async {
        store.setInUse(false)
        await eventually { sleeper.isWaiting(for: .seconds(30)) }
        #expect(link.disconnects.isEmpty)
        sleeper.fire(.seconds(30))
        await eventually { link.disconnects == [bulb] }
        link.send(.disconnected(bulb, nil))
        await eventually { light.connection == .idle }

        light.setBrightness(Brightness(raw: 90)!)
        #expect(light.connection == .connecting)
        #expect(link.connects == [bulb, bulb])
        link.send(.connected(bulb))
        await eventually { link.writes == [hex("02015a")] }
    }

    /// The idle release fails a write still in flight. What is queued behind it waits for the app to open: a
    /// reconnect for it would take the bulb back from the phone with no window open.
    @Test(arguments: [nil, LinkError.unreachable, .other("CBErrorDomain 0")], [true, false])
    func aWriteTheIdleReleaseFailsLeavesItsQueueForTheApp(drop: LinkError?, writeFailsFirst: Bool) async {
        light.setBrightness(Brightness(raw: 10)!)
        await eventually { link.writesWaiting == 1 }
        light.setBrightness(Brightness(raw: 20)!)
        store.setInUse(false)
        await eventually { sleeper.isWaiting(for: .seconds(30)) }
        sleeper.fire(.seconds(30))
        await eventually { link.disconnects == [bulb] }

        func failWrite() async {
            link.completeWrite(throwing: .unreachable)
            await eventually { light.lastWriteError == .unreachable }
        }

        if writeFailsFirst { await failWrite() }
        link.deliverLate(.disconnected(bulb, drop))
        // The name change confirms the store handled the preceding drop even when the light stays idle.
        link.deliverLate(.discovered(bulb, name: "Desk lamp", rssi: -60))
        await eventually { light.name == "Desk lamp" }
        if !writeFailsFirst { await failWrite() }
        #expect(link.connects == [bulb], "the queued brightness reconnected a released bulb")
        #expect(light.connection == .idle)

        store.setInUse(true)
        #expect(link.connects == [bulb, bulb])
        link.send(.connected(bulb))
        await eventually { link.writes.count == 2 }
        #expect(link.writes.last == hex("020114"), "the queued brightness was lost instead of waiting for the app")
        link.completeWrite()
    }

    /// An intent sent after the release, while the write it cut off is still finishing, is the user acting, not
    /// a queue left over, so it reconnects.
    @Test func anIntentWhileTheReleaseFinishesAWriteStillReconnects() async {
        light.setBrightness(Brightness(raw: 10)!)
        await eventually { link.writesWaiting == 1 }
        store.setInUse(false)
        await eventually { sleeper.isWaiting(for: .seconds(30)) }
        sleeper.fire(.seconds(30))
        await eventually { light.connection == .idle }
        light.setBrightness(Brightness(raw: 20)!)
        link.completeWrite(throwing: .unreachable)
        link.send(.disconnected(bulb, nil))
        await eventually { link.connects.count == 2 }
        link.send(.connected(bulb))
        await eventually { link.writes.count == 2 }
        #expect(link.writes.last == hex("020114"), "the intent stalled until the app opened")
    }

    /// The new connection can come up before the write the release cut off reports its failure. That failure belongs
    /// to the old connection, so the intent queued behind it goes out on the new one.
    @Test func anOldWriteFailingAfterTheNewConnectionDoesNotStallIt() async {
        light.setBrightness(Brightness(raw: 10)!)
        await eventually { link.writesWaiting == 1 }
        store.setInUse(false)
        await eventually { sleeper.isWaiting(for: .seconds(30)) }
        sleeper.fire(.seconds(30))
        await eventually { light.connection == .idle }
        light.setBrightness(Brightness(raw: 20)!)
        await eventually { link.connects.count == 2 }
        link.send(.disconnected(bulb, nil))
        link.send(.connected(bulb))
        await eventually { light.connection == .connected }
        link.completeWrite(throwing: .unreachable)
        await eventually { link.writes.count == 2 }
        #expect(link.writes.last == hex("020114"), "the intent waited for a drop that had already come")
    }

    /// A reconnect can come up just as the idle release fires, with its ready event still on the way. That event is
    /// for a connection the release closed, so the intent queued for it waits for the app instead of going out on it.
    @Test func aConnectionReadyAfterTheReleaseKeepsItsQueueForTheApp() async {
        light.setBrightness(Brightness(raw: 10)!)
        await eventually { link.writesWaiting == 1 }
        light.setBrightness(Brightness(raw: 20)!)
        store.setInUse(false)
        await eventually { sleeper.isWaiting(for: .seconds(30)) }
        link.drop(bulb, .unreachable)
        await eventually { link.connects.count == 2 }
        sleeper.fire(.seconds(30))
        await eventually { light.connection == .idle }
        link.deliverLate(.connected(bulb))
        for _ in 0..<50 { await Task.yield() }
        #expect(light.connection == .idle)
        #expect(link.writes == [hex("02010a")], "the intent went out on a connection the release closed")

        store.setInUse(true)
        await eventually { link.connects.count == 3 }
        link.send(.connected(bulb))
        await eventually { link.writes.count == 2 }
        #expect(link.writes.last == hex("020114"), "the intent was lost before the app opened")
    }

    /// The app can open again while the released connection's ready event and drop are still on their way. Those
    /// belong to the closed connection, and the new one must still be taken up when it is ready.
    @Test func aReopenWhileTheReleasedConnectionsEventsArriveTakesUpTheNewOne() async {
        store.setInUse(false)
        await eventually { sleeper.isWaiting(for: .seconds(30)) }
        sleeper.fire(.seconds(30))
        await eventually { light.connection == .idle }
        store.setInUse(true)
        await eventually { link.connects.count == 2 }
        link.deliverLate(.connected(bulb))
        link.deliverLate(.disconnected(bulb, nil))
        for _ in 0..<50 { await Task.yield() }
        link.send(.connected(bulb))
        for _ in 0..<50 { await Task.yield() }
        #expect(light.connection == .connected, "the new connection came up and the light did not take it")
    }

    @Test func aQuickReopenReadsOnceAndTogglesOnlyOnTheNewReport() async {
        await release()
        store.setInUse(true)
        store.setInUse(false)
        link.holdsReads = true

        // Run the idle release and reopen in the same actor turn. Both ready events are in the stream
        // by the time the store handles the first one, and the link is already up again.
        link.send(.connected(bulb))
        notify(brightness: 48)
        light.release()
        link.send(.disconnected(bulb, nil))
        store.setInUse(true)
        light.togglePower()
        link.send(.connected(bulb))
        link.send(.discovered(bulb, name: "Desk lamp", rssi: -60))
        await eventually { light.name == "Desk lamp" && link.readsWaiting > 0 }

        #expect(link.readsWaiting == 1)
        #expect(light.reported?.brightness.raw == 125)
        #expect(light.isUnconfirmed)
        #expect(link.writes.isEmpty)
        while link.readsWaiting > 0 { link.answerRead(hex("01010002017d03022001")) }
        await eventually { light.reported?.isOn == false && !link.writes.isEmpty }
        #expect(link.writes == [hex("010101")])
        link.completeWrite()
    }

    @Test func aQuickReopenKeepsAToggleAcrossTheOldConnectionsDrop() async {
        store.setInUse(false)
        link.drop(bulb, .unreachable)
        light.release()
        store.setInUse(true)
        light.togglePower()
        link.holdsReads = true
        link.send(.connected(bulb))
        await eventually { link.readsWaiting == 1 }
        link.send(.state(bulb, hex("01010002017d03022001")))
        await eventually { light.reported?.isOn == false }
        #expect(light.connection == .connected)
        #expect(!light.isUnconfirmed)
        await eventually { light.isSettled || !link.writes.isEmpty }
        #expect(link.writes == [hex("010101")])
        link.answerRead(hex("01010002017d03022001"))
        if link.writesWaiting > 0 { link.completeWrite() }
    }

    /// Releases the bulb as the idle timer does and lets the drop arrive.
    func release() async {
        store.setInUse(false)
        await eventually { sleeper.isWaiting(for: .seconds(30)) }
        sleeper.fire(.seconds(30))
        await eventually { light.connection == .idle }
        link.send(.disconnected(bulb, nil))
    }

    /// A reply to a read from an earlier connection can arrive after a new one came up. It describes the bulb
    /// before the new connection, so it must not decide a toggle held for the new one.
    @Test func aReadFromAnEarlierConnectionDoesNotDecideAHeldToggle() async {
        link.holdsReads = true
        await release()
        store.setInUse(true)
        link.send(.connected(bulb))
        await eventually { link.readsWaiting == 1 }
        await release()
        store.setInUse(true)
        light.togglePower()
        link.send(.connected(bulb))
        await eventually { link.readsWaiting == 2 }

        link.answerRead(hex("01010102017d03022001"))
        for _ in 0..<50 { await Task.yield() }
        #expect(link.writes.isEmpty, "the earlier connection's report decided the toggle")
        link.answerRead(hex("01010002017d03022001"))
        await eventually { !link.writes.isEmpty }
        #expect(link.writes == [hex("010101")], "a toggle of a bulb that reports off must switch it on")
    }

    /// Releases the bulb as the idle timer does, then lets something else switch it off.
    func releaseAndSwitchOffElsewhere() async {
        store.setInUse(false)
        await eventually { sleeper.isWaiting(for: .seconds(30)) }
        sleeper.fire(.seconds(30))
        await eventually { link.disconnects == [bulb] }
        link.send(.disconnected(bulb, nil))
        await eventually { light.connection == .idle }
        link.stateToRead = hex("01010002017d03022001")
    }

    @Test func aPowerToggleAfterAnIdleReleaseActsOnWhatTheBulbReportsNow() async {
        await releaseAndSwitchOffElsewhere()
        #expect(light.displayed?.isOn == true, "the last state seen is still shown")

        light.togglePower()
        #expect(light.displayed?.isOn == false, "the press shows at once")
        #expect(light.connection == .connecting)
        link.send(.connected(bulb))
        await eventually { !link.writes.isEmpty }
        #expect(link.writes == [hex("010101")], "the toggle was decided on the state from before the release")
        #expect(light.displayed?.isOn == true)
    }

    @Test func reopeningShowsTheLastStateSeenAsUnconfirmedUntilTheBulbReports() async {
        #expect(!light.isUnconfirmed)
        await releaseAndSwitchOffElsewhere()
        #expect(light.isUnconfirmed, "a panel mounted before the reconnect began showed the old state in full")

        store.setInUse(true)
        #expect(light.connection == .connecting)
        #expect(light.displayed?.isOn == true)
        #expect(light.isUnconfirmed, "the state from before the release was shown as the bulb's")

        link.send(.connected(bulb))
        await eventually { light.reported?.isOn == false }
        #expect(!light.isUnconfirmed)
        #expect(light.displayed?.isOn == false)
    }

    @Test func aSecondPressBeforeTheBulbReportsUndoesTheFirst() async {
        await releaseAndSwitchOffElsewhere()
        light.togglePower()
        light.togglePower()
        #expect(light.displayed?.isOn == true)

        link.send(.connected(bulb))
        await eventually { light.reported?.isOn == false }
        for _ in 0..<50 { await Task.yield() }
        #expect(link.writes.isEmpty)
    }

    @Test func aSceneChosenAfterAToggleIsNotUndoneByIt() async {
        await releaseAndSwitchOffElsewhere()
        light.togglePower()
        light.apply(LightScene(name: "Bright", patch: ScenePatch(brightness: Brightness(raw: 254)!)))

        link.send(.connected(bulb))
        await eventually { link.writesWaiting == 1 }
        link.completeWrite()
        await eventually { light.reported?.isOn == false }
        for _ in 0..<50 { await Task.yield() }
        #expect(link.writes == [hex("0101010201fe")], "the earlier toggle switched the scene's light off")
    }

    @Test func aFailedReconnectForgetsAToggleThatWasWaiting() async {
        await releaseAndSwitchOffElsewhere()
        light.togglePower()
        link.send(.disconnected(bulb, .unreachable))
        await eventually { light.connection == .unreachable }
        #expect(light.displayed?.isOn == true, "the press that went nowhere is no longer shown")

        light.retry()
        link.send(.connected(bulb))
        await eventually { light.reported?.isOn == false }
        for _ in 0..<50 { await Task.yield() }
        #expect(link.writes.isEmpty, "a press from before the failed connect fired later")
    }

    @Test func aFailedFirstReadLeavesTheToggleForAFreshReport() async {
        await releaseAndSwitchOffElsewhere()
        link.readFailure = .other("read failed")
        store.setInUse(true)
        light.togglePower()
        link.send(.connected(bulb))
        await eventually { link.reads == 2 }
        #expect(light.isUnconfirmed)
        #expect(link.writes.isEmpty)

        link.send(.state(bulb, link.stateToRead))
        await eventually { light.reported?.isOn == false }
        #expect(!light.isUnconfirmed)
        await eventually { !link.writes.isEmpty }
        #expect(link.writes == [hex("010101")])
        link.completeWrite()
    }

    @Test func aMalformedFirstReadTimesOutWithoutGuessingOrPolling() async {
        await releaseAndSwitchOffElsewhere()
        let off = link.stateToRead
        link.stateToRead = Data()
        light.togglePower()
        link.send(.connected(bulb))
        await eventually { sleeper.isWaiting(for: Light.firstReportTimeout) }
        #expect(light.isUnconfirmed)
        sleeper.fire(Light.firstReportTimeout)
        await eventually { light.connection == .noReport }
        #expect(light.isSettled)
        #expect(light.isUnconfirmed)
        #expect(light.displayed?.isOn == true)
        #expect(link.reads == 2)
        #expect(!link.scanning)

        link.send(.state(bulb, off))
        await eventually { light.reported?.isOn == false }
        #expect(light.connection == .connected)
        #expect(!light.isUnconfirmed)
        #expect(light.isSettled)
        #expect(link.writes.isEmpty)
    }

    @Test func aNotificationWinsOverAnOutstandingFirstReadAndItsTimeout() async {
        await releaseAndSwitchOffElsewhere()
        link.holdsReads = true
        store.setInUse(true)
        link.send(.connected(bulb))
        await eventually { link.readsWaiting == 1 && sleeper.isWaiting(for: Light.firstReportTimeout) }
        link.send(.state(bulb, link.stateToRead))
        await eventually { light.reported?.isOn == false }

        link.answerRead(hex("01010102017d03022001"))
        sleeper.fire(Light.firstReportTimeout)
        for _ in 0..<50 { await Task.yield() }
        #expect(light.connection == .connected)
        #expect(!light.isUnconfirmed)
        #expect(light.displayed?.isOn == false)
    }

    @Test func aLightWithNoStateAndAStuckReadCanRetry() async {
        let other = BulbID(UUID())
        link.holdsReads = true
        let newLight = store.add(other)
        link.send(.connected(other))
        await eventually { link.readsWaiting == 1 && sleeper.isWaiting(for: Light.firstReportTimeout) }
        sleeper.fire(Light.firstReportTimeout)
        await eventually { newLight.connection == .noReport }
        #expect(newLight.displayed == nil)
        #expect(!link.scanning)

        store.target?.retryUnreachable()
        #expect(link.disconnects == [other])
        #expect(link.connects == [bulb, other, other])
        link.send(.disconnected(other, nil))
        link.send(.connected(other))
        await eventually { link.readsWaiting == 2 }
        link.answerRead(hex("01010002017d03022001"))
        link.answerRead(link.stateToRead)
        await eventually { newLight.reported?.isOn == true }
        #expect(newLight.displayed?.isOn == true)
    }

    @Test func aPowerToggleWhileConnectedIsSentAtOnce() async {
        light.togglePower()
        await eventually { link.writes == [hex("010100")] }
    }

    @Test func bluetoothSwitchedOffForgetsAToggleThatWasWaiting() async {
        await releaseAndSwitchOffElsewhere()
        light.togglePower()
        link.send(.bluetooth(.off))
        await eventually { store.bluetooth == .off }
        #expect(light.displayed?.isOn == true, "no report is coming, so the press is no longer shown")
    }

    @Test func scanningStopsWhileTheBulbIsConnected() async {
        #expect(!link.scanning, "kept scanning with the bulb connected")
        link.send(.disconnected(bulb, .unreachable))
        await eventually { light.connection == .unreachable }
        #expect(link.scanning)
    }

    @Test func idleReleaseStopsScanningUntilTheAppReopens() async {
        // The bulb is out of reach, so the store is scanning for it when the app closes.
        link.send(.disconnected(bulb, .unreachable))
        await eventually { light.connection == .unreachable }
        store.setInUse(false)
        await eventually { sleeper.isWaiting(for: .seconds(30)) }
        #expect(link.scanning)
        sleeper.fire(.seconds(30))
        await eventually { link.disconnects == [bulb] }
        #expect(!link.scanning, "an idle app kept scanning for bulbs")

        store.setInUse(true)
        #expect(link.scanning)
    }

    @Test func idleReleaseDuringAConnectLetsReopeningReconnect() async {
        // Hidden app: the bulb dropped, and a connect started (Bluetooth came back) just before the idle timer fired.
        link.send(.disconnected(bulb, .unreachable))
        await eventually { light.connection == .unreachable }
        store.setInUse(false)
        light.retry()
        #expect(light.connection == .connecting)

        await eventually { sleeper.isWaiting(for: .seconds(30)) }
        sleeper.fire(.seconds(30))
        await eventually { link.disconnects == [bulb] }
        link.send(.disconnected(bulb, nil))
        for _ in 0..<50 { await Task.yield() }
        #expect(light.connection == .idle, "stuck connecting after the idle release")

        store.setInUse(true)
        #expect(link.connects.count == 3)
    }

    @Test func bluetoothRestartKeepsAnIdleReleaseUntilTheAppReopens() async {
        store.setInUse(false)
        await eventually { sleeper.isWaiting(for: .seconds(30)) }
        sleeper.fire(.seconds(30))
        await eventually { link.disconnects == [bulb] }
        link.send(.disconnected(bulb, nil))
        await eventually { light.connection == .idle }

        link.send(.bluetooth(.off))
        await eventually { store.bluetooth == .off }
        link.send(.bluetooth(.on))
        await eventually { store.bluetooth == .on }
        #expect(link.connects == [bulb], "reclaimed the bulb while the app was closed")
        #expect(light.connection == .idle)

        store.setInUse(true)
        #expect(link.connects == [bulb, bulb])
    }

    @Test func reopeningBeforeTheDelayKeepsTheConnection() async {
        store.setInUse(false)
        await eventually { sleeper.isWaiting(for: .seconds(30)) }
        store.setInUse(true)
        sleeper.fire(.seconds(30))
        for _ in 0..<50 { await Task.yield() }
        #expect(link.disconnects.isEmpty)
    }

    @Test func aFailedConnectKeepsTheQueuedIntentWithoutConnectingAgain() async {
        link.send(.disconnected(bulb, .unreachable))
        await eventually { light.connection == .unreachable }
        light.setBrightness(Brightness(raw: 93)!)
        #expect(link.connects.count == 2)

        link.send(.disconnected(bulb, .unreachable))
        await eventually { light.connection == .unreachable }
        for _ in 0..<50 { await Task.yield() }
        #expect(link.connects.count == 2, "a bulb that is gone was retried without being asked")

        light.retry()
        link.send(.connected(bulb))
        await eventually { link.writes == [hex("02015d")] }
    }

    @Test func retryReconnectsAnUnreachableBulb() async {
        link.send(.disconnected(bulb, .unreachable))
        await eventually { light.connection == .unreachable }
        light.retry()
        #expect(light.connection == .connecting)
        link.send(.connected(bulb))
        await eventually { light.connection == .connected }
    }

    @Test func retryAfterPairingDropsTheRefusedLinkAndConnectsAgain() async {
        link.send(.disconnected(bulb, .notPaired))
        await eventually { light.connection == .needsPairing }
        light.retry()
        #expect(link.disconnects == [bulb])
        #expect(link.connects.count == 2)
        // The drop retry asked for arrives after its reconnect began, and must not end it.
        link.send(.disconnected(bulb, nil))
        for _ in 0..<50 { await Task.yield() }
        #expect(light.connection == .connecting)
        #expect(link.connects.count == 2)
        link.send(.connected(bulb))
        await eventually { light.connection == .connected }
    }

    @Test func retryDoesNothingWhileConnected() {
        light.retry()
        #expect(link.connects == [bulb])
        #expect(light.connection == .connected)
    }
}

@MainActor
struct BulbNameTests {
    @Test func addedBulbNameIsRememberedAcrossLaunches() async {
        let suite = "BulbNameTests-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let bulb = BulbID(UUID())

        let link = FakeLink()
        let store = LightStore(link: link, defaults: defaults)
        #expect(store.lights.isEmpty)
        link.send(.discovered(bulb, name: "Desk lamp", rssi: -50))
        await eventually { !store.discovered.isEmpty }
        store.add(bulb)
        #expect(store.lights.first?.name == "Desk lamp")

        let relaunched = LightStore(link: FakeLink(), defaults: defaults)
        #expect(relaunched.lights.first?.name == "Desk lamp")
    }

    @Test func renamedBulbUpdatesTheName() async {
        let link = FakeLink()
        let store = LightStore(link: link, defaults: nil)
        let bulb = BulbID(UUID())
        store.add(bulb)
        link.send(.discovered(bulb, name: "Hue lamp", rssi: -60))
        await eventually { store.lights.first?.name == "Hue lamp" }
    }
}
