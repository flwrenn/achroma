# Architecture

Achroma controls Philips Hue Bluetooth bulbs from macOS, one or several. This document fixes the module boundaries and core types.

## Build

A Swift package, no Xcode project.

```
Package.swift                 Swift tools 6.4, deployment target macOS 27
Sources/BulbKit/              library: protocol, Bluetooth link, state store
  Model/
    LightState.swift          Brightness, Mireds, LightColor, Effect, LightState, LightPatch
    Light.swift               @Observable, one per remembered bulb: its connection, state, and write queue
    LightTarget.swift         what the controls act on: one light, or all of them
    Scenes.swift              LightScene and its UserDefaults storage
  Codec/
    HueCodec.swift            pure encode/decode of the bulb's bytes
    ColorMath.swift           wheel hue/saturation <-> CIE xy clamped to gamut C, xy and kelvin -> display RGB
  Link/
    BulbLink.swift            the link protocol, LinkEvent, LinkError, BulbID
    CoreBluetoothLink.swift   CoreBluetooth adapter behind the protocol
    SimulatedLink.swift       a link with no Bluetooth, for --simulate and --snapshot
  Store/
    LightStore.swift          @Observable owner of what the lights share: Bluetooth, the list, the selection
Sources/AchromaUI/            library: SwiftUI app, window, menu bar panel, and Settings, plus the --simulate and --snapshot modes
  App/                        the App and its delegate, Settings and open at login, launch modes, snapshots, intents
  Window/                     the main window, its stage, the lights sidebar, and the bouquet
  Panel/                      the menu bar panel
  Controls/                   orb and glow, sliders, color wheel and temperature disc, mode picker, scene and effect lists, the clock animations tick on
  Presentation/               what the interface shows and says for a target, and how a light looks on screen
  Theme.swift                 design tokens
Sources/Achroma/              executable: the @main entry, which starts AchromaUI
Sources/achroma-cli/          executable: drives a real bulb through LightStore, for testing without the UI
Sources/achroma-probe/        executable: runs the idle release races against a real bulb, timed by hooks on the link
Tests/BulbKitTests/           codec tests on captured bytes, light and store tests on a fake link
Tests/AchromaUITests/         bouquet layout, sidebar, presentation, launch modes, and the temperature disc's geometry
scripts/bundle.sh             swift build -c release, wrap into dist/Achroma.app, ad-hoc codesign
```

`bundle.sh` writes an `Info.plist` with `NSBluetoothAlwaysUsageDescription` and `LSUIElement` unset, so the app has a Dock icon and a window. macOS refuses Bluetooth to an unbundled binary that lacks this key, so the app is always run from the bundle. It also writes `AchromaCommit`, the full hash of the commit the bundle was built from, as the checkout stood when the build started. `-dirty` is appended when `git status --porcelain --untracked-files=normal` lists anything, so untracked files count whatever `status.showUntrackedFiles` says, or when git cannot read the status. The value is `unknown` when the project folder is not the top of its own git checkout, as with an export unpacked inside another repository.

`achroma-cli` has no `Info.plist`. Run from a terminal, macOS attributes its Bluetooth use to the terminal app, which already holds the permission. Usage: `achroma-cli [--id <uuid>] scan | status | on | off | brightness <1-100> | white <kelvin> | color <x> <y> | effect <name> [speed] | effect stop`.

`achroma-probe <uuid> [rounds] [transcript-file]` runs the same way. It wraps `CoreBluetoothLink` in a link that records Bluetooth availability, every session event, and each read and write, and fires the idle release or a reopen when a write or read starts or a disconnect goes out. Quit Achroma first, or it can hold the bulb. The probe writes only brightness and puts it back.

## Shapes considered

| | One controller | Codec, link, store |
|---|---|---|
| Owner of light state | the controller, mixed with CoreBluetooth delegate code | `LightStore` only |
| Testable without a bulb | no | codec on captured bytes, store on a fake link |
| What views must know | CoreBluetooth error cases leak into views | `LightStore` intents and `DisplayedLight` |

Chosen: codec, link, store. Each piece of state has one owner and views know only the store.

## Core types (BulbKit)

```swift
public struct Brightness  // 1...254, the bulb's raw scale. Percent conversion lives here only.
public struct Mireds      // 153...500. Kelvin conversion lives here only.

public enum LightColor: Equatable, Codable {
    case white(Mireds)
    case xy(x: Double, y: Double)        // CIE 1931, 0...1
}

public enum Effect: UInt8, CaseIterable, Codable {
    case candle = 1, fireplace = 2, prism = 3, sunrise = 9, sparkle = 10, opal = 11,
         glisten = 12, sunset = 13, underwater = 14, cosmos = 15, sunbeam = 16, enchant = 17
}

public struct LightState: Equatable, Codable {
    public var isOn: Bool
    public var brightness: Brightness
    public var color: LightColor
    public var effect: RunningEffect?            // nil means no effect running
}

public struct RunningEffect: Equatable, Codable {
    public var effect: Effect
    public var speed: UInt8
}

/// A partial change. Every field optional; merging two patches keeps the later value per field.
public struct LightPatch: Equatable {
    public var isOn: Bool?
    public var brightness: Brightness?
    public var color: LightColor?
    public var effect: EffectChange?             // .start(Effect, speed) or .stop
    public var transition: Duration?
    public func merged(with later: LightPatch) -> LightPatch
}
```

## HueCodec (pure)

Everything goes through characteristic `932c32bd-0007-…`, a list of TLV records `[tag, length, value…]`:

| tag | field | value |
|---|---|---|
| 1 | on | 1 byte bool |
| 2 | brightness | 1 byte |
| 3 | color temperature | uint16 LE mireds |
| 4 | color xy | uint16 LE x, uint16 LE y, each scaled by 0xFFFF |
| 5 | transition | uint16 LE, units of 100 ms |
| 6 | effect | 1 byte effect id, 0 stops |
| 8 | effect speed | 1 byte |

```swift
enum HueCodec {
    static func decodeState(_ bytes: Data) throws -> LightState
    static func encode(_ patch: LightPatch) -> Data
    static func decodePatch(_ bytes: Data) throws -> LightPatch   // the bulb's side of a write, for SimulatedLink
    static func encode(_ state: LightState) -> Data               // a full snapshot, for SimulatedLink
}
```

Unknown tags are skipped, never fatal. Notifications on 0007 are full snapshots, so every notification decodes with `decodeState`.

`encode` leaves out an effect stop when the patch also carries a color. Measured on the bulb with candle running: a color alone ends the effect and applies the color. A stop record in the same write, before or after the color, reverts to the effect's base color. A stop with a brightness change keeps the brightness. `LightStore.setColor` therefore sends `effect: .stop` in its patch, so `displayed` drops the effect at once, and the codec drops it from the bytes.

Fixtures captured from the real LCA012 bulb:

| bytes | meaning |
|---|---|
| `01010102017d03022001` | on, brightness 125, white 288 mireds (3472K) |
| `01010102017d0404a3ac3852` | on, brightness 125, xy (0.6744, 0.3212) |
| `0101010201440404427e3d6a060101080180` | on, brightness 68, xy, candle at speed 128 |
| `02013005020a00` | encode: brightness 48 over 1 s |

## Shapes considered for several lights

| | One store, a record per bulb | One `Light` per bulb, a store for what they share |
|---|---|---|
| Per-bulb write path | every method takes a bulb id and looks its record up | the single-bulb state machine, unchanged, one instance per bulb |
| Owner of Bluetooth, the list, the selection | the same class as every bulb's queue | `LightStore` only |
| What views control | a store plus an id | a `LightTarget`: one light, or all of them |
| One bulb | a dictionary with one entry and the same lookups | a list of one |

Chosen: one `Light` per bulb. The write path was measured on a real bulb, so it moved as it was instead of being rewritten around an index.

## BulbLink (CoreBluetooth adapter)

```swift
struct BulbID: Hashable, Codable { let uuid: UUID }  // CoreBluetooth peripheral identifier

@MainActor protocol BulbLink: AnyObject {         // main actor: the store calls it, CoreBluetooth delivers on the main queue
    var events: AsyncStream<LinkEvent> { get }
    func start()                                  // power-on
    func connect(_ bulb: BulbID) -> Int           // the token for this bulb's session
    func disconnect(_ bulb: BulbID)
    func isReady(_ bulb: BulbID) -> Bool          // a session is up now; a .connected event alone may be stale
    func setScanning(_ wanted: Bool)              // scans for FE0F exactly while wanted and Bluetooth is on
    func write(_ data: Data, to bulb: BulbID) async throws    // to 0007, with response
    func readState(of bulb: BulbID) async throws -> Data      // from 0007
}

enum LinkEvent {
    case bluetooth(BluetoothAvailability)         // .on, .off, .unauthorized, .pending(awaitingPermission:)
    case discovered(BulbID, name: String, rssi: Int)
    case session(BulbID, token: Int, SessionEvent)
}

enum SessionEvent {
    case connected                                // after 0007 is found and notifying
    case state(Data)                              // 0007 notification, a full snapshot
    case disconnected(LinkError?)                 // nil when the disconnect was requested
}

enum LinkError: Error { case notPaired, unreachable, other(String) }
```

The link holds one session per bulb, keyed by the peripheral's identifier. Each session has its own connect timeout, its own write in flight, and its own read in flight, so two bulbs never wait on each other. Losing Bluetooth power ends every session.

Two facts the adapter owns, both found on the real bulb:

- Service discovery must be limited to `932c32bd-0000-…`. Unfiltered discovery fails because macOS blocks one unrelated characteristic.
- A read or write that fails with "insufficient authentication" or "insufficient encryption" maps to `LinkError.notPaired`. The UI answers it with the Make Discoverable steps.

Scanning matches advertisements carrying service `FE0F`. The link scans exactly when told, and the store decides when: until the idle release, while the UI lists bulbs to add, while there are no lights, or while some light is not connected. With one light that is the old rule, scan until it connects. An app that sits in the menu bar does not scan. Measured on the bulb: after an idle release with scanning off, reopening reconnects in about 1 s.

A remembered bulb seen advertising while its light is `.unreachable` reconnects while the window or the panel is on screen. A lamp switched off at the wall used to stay at "Can't reach" after it came back, until the user pressed Try again: the scan that runs while it is gone saw it, and the store only took its name. A light that needs pairing is not reconnected on sight, because macOS would show its pairing prompt with no press from the user, and an idle light waits for the app to open, as after a login start.

Each bulb gets one automatic try per 20 s (`LightStore.rescanDelay`). The first sighting reconnects at once, and later sightings wait out the rest of the delay. Measured on macOS 27 with scanning on, the LCA012 was reported 16 to 17 times in 4 s within one scan, and a bulb that connects and drops again is seen at once by the fresh scan the drop starts, so without the wait a bulb that keeps failing would be tried at every report. A bulb that advertises but keeps refusing is therefore tried about every 20 s, each try ending at the link's 15 s connect timeout at the latest.

CoreBluetooth's documented default is one report per bulb per scan. A bulb can use that report while it is still connecting. When a light becomes unreachable, the store schedules a shared fallback scan after 20 s. If the bulb already has a retry timer, that timer covers the failure.

While the window or panel is open, the first timer with an eligible bulb restarts the scan for all of them. A bulb still waiting out its delay can use up its only report in that fresh scan. In that case its own timer restarts the scan when the delay ends. A successful connection clears that bulb's request.

The link holds no preferences. The store remembers the lights.

## Light (one bulb's state)

```swift
@MainActor @Observable final class Light: Identifiable {
    let id: BulbID
    private(set) var name: String?                // advertised name, remembered so it shows before the bulb is seen again
    private(set) var connection: Connection
    private(set) var reported: LightState?        // last state the bulb sent
    var displayed: LightState? { get }            // reported with the target overlay applied
    private(set) var lastWriteError: LinkError?   // why the most recent write failed, nil once one succeeds
    var isSettled: Bool { get }                   // nothing pending, in flight, or awaiting confirmation

    func setPower(_ on: Bool)
    func togglePower()                            // held until the bulb reports, when `reported` is not current
    func setBrightness(_ value: Brightness)
    func setColor(_ color: LightColor)
    func startEffect(_ effect: Effect, speed: UInt8)
    func stopEffect()
    func apply(_ scene: LightScene)
    func retry()                                  // reconnect from unreachable, noReport, needsPairing, or idle
}

enum Connection: Equatable {
    case waitingForBluetooth                      // Bluetooth is not on; LightStore.bluetooth says why
    case connecting, connected
    case noReport                                 // link up, first report overdue
    case needsPairing, unreachable
    case idle                                     // released after the idle delay; the next intent reconnects
}
```

A `Light` is the only owner of its bulb's state and its write queue. The store creates lights and routes each link event to the light it names. Nothing else constructs one.

`retry` after `needsPairing` disconnects first, because a link the bulb refused can stay up and `connect` ignores a bulb it already holds. CoreBluetooth answers that cancel later with `didDisconnectPeripheral`, which would end the new session on the same peripheral, so the link records the cancel and holds the new connect until the answer arrives (measured on the bulb: without this, the immediate reconnect failed 3 of 3 times). The store ignores the requested drop once the retry has a new session token. A refused link that the bulb drops by itself leaves the light `.needsPairing`, not `.unreachable`, so the pairing steps stay on screen and no reconnect on sight raises the prompt.

The link records a cancel only when the peripheral is not already `.disconnected`, because a link the bulb dropped gets no answer. That check cannot see a drop whose callback is still on its way. Traced on macOS 27: `-[CBCentralManager handlePeripheralDisconnectionCompleted:]` sets `peripheral.state` and calls `didDisconnectPeripheral` in the same main-queue block, and it is the only disconnect handler the class has. No main-actor code runs between the two. A cancelled connect that is still pending, as after the 15 s connect timeout, does get the answer: `didDisconnectPeripheral` with no error, within 5 ms, in 6 of 6 cancels 0 to 250 ms after the connect (LCA012, software 1.164.2, macOS 27.2).

Write path, a small state machine per light:

- `pending: LightPatch?` collects intents while a write is in flight. Each new intent merges into it.
- `inFlight: Write?` holds the write the bulb has not acknowledged yet, the connection it went out on, and whether the idle release cut it. When it finishes and `pending` is non-empty, the light sends `pending` as one write. A slider drag therefore costs one write per round trip, not one per mouse event.
- When the link dies under a write, the link fails the write with `.unreachable`, whatever ended the session, and reports `.disconnected` with the reason after it. The light does not flush `pending` onto the dead link. It puts the cut write back in front of the queued intents, where newer values win, and the `.disconnected` event reconnects for them. A write is sent again once. If a drop cuts it a second time with nothing asked since, the light gives it up, because a bulb that drops at every write would otherwise be connected and dropped without end. Whatever was asked in between goes out with it and gets a second try of its own. A write the idle release cut is not sent again (see the release rules below). A failed connect does not reconnect by itself, so a bulb that is gone ends at `.unreachable` with the intents still queued for the next connection: Try again, a new intent, or the bulb being seen again.

Measured on the LCA012 (software 1.164.2) on 2026-12-22, macOS 27.2, by cancelling the CoreBluetooth connection behind the link's back 0, 10, or 20 ms after a write went out, twice each. CoreBluetooth reports that as a disconnect nobody asked for. The write reached the bulb on the next connection in 6 of 6, 1.0 to 1.4 s after it was asked for. Before writes were sent again it was lost in 6 of 6, and a single press with nothing queued behind it did not reconnect the light either. A write cut by the idle release was not sent again after a reopen, in 3 of 3. Every write carried the brightness the lamp already had. A bulb that loses power or walks out of range was not tried.

Target overlay: the bulb notifies intermediate values during fades (measured: a 1 s fade sent `5d`, `3e`, `30`, about every 400 ms). `displayed` applies the latest requested value per field over `reported`, and a field's target clears when `reported` matches it or 2 s after its write completed, whichever comes first. A match counts only once the bulb has acknowledged the write carrying that value: while the field is still in `pending` or `inFlight`, a fade passing through the same value confirms nothing. This keeps sliders from jumping back mid-drag.

Measured on the bulb with no transition in the write: the acknowledgement arrives 34 to 60 ms after the write, the first notification 120 to 400 ms after it, and the final value 510 to 790 ms after it. In 10 of 10 writes that changed the light, the acknowledgement came before every notification. So at the moment a write is acknowledged, `reported` is always older than the write, and it must not confirm the target. A brightness of 42 followed at once by the old 102 was reported as 93, 96, or 98 and then 102, so confirming from the old report would show that dip. A write that changes nothing gets no notification, and its target clears at the 2 s timeout.

A power change moves the brightness too. Measured on the bulb resting at 102, in 4 of 4 toggles: switched on, it reported 63 or 66 and then 102, and switched off, 84 or 88 and then 102, with the passing value about 400 ms before the final one. The write carries only the power, so nothing overlaid that brightness and the percentage and slider jumped. A power intent therefore also holds the brightness the bulb last reported as a target, without writing it. It clears like any other target: when the bulb reports it again after the acknowledgement, or 2 s after the write completed. A failed write clears only the values it carried, so a failed power write leaves the brightness to that timeout. The hold applies only after the bulb has reported on this connection.

State from before a release: `reported` survives an idle release or a drop, so the controls stay on screen, but the phone or a Hue automation may have changed the bulb since. The first read on a connection decides only for that connection: `connectToken` counts connects, and a reply or error that lands after a newer connect began is ignored, since it describes the bulb before it. A power toggle decided on that state would send the bulb the state it is already in, and the press would seem to do nothing (measured on the bulb once fixed: with the app released and the lamp switched on from elsewhere, a press on an orb that still read "turn on" switched the lamp off). `togglePower` therefore holds a toggle made before the bulb has reported on the present connection. The toggle shows at once in `displayed`, a second press undoes it, an intent that sets the power outright (a scene, a power change) replaces it, and a failed connect forgets it. The first report decides it: the bulb is switched to the opposite of what it reported. A target of several lights does not hold: it switches all of them off when any is displayed on, and on when none is. Only the power toggle is treated this way. An effect toggle and "turn on if off" still decide on the state on screen, which the report corrects about a second after the app reopens.

Until that report, `Light.isUnconfirmed` is true, from the idle release on, so a panel drawn before its reconnect starts is already blank. `Presentation.readout` says what the controls may draw: `.reading` while any light of the target waits for its report, `.unanswered` when a single light connected but sent no usable state (`.noReport`), and `.known` otherwise. A silent light among several leaves the others' state on screen. Its own row shows its ring and the alert names it. Until the readout is `.known`, `controlled` is `nil` and the controls draw no state at all, neither lit nor dark. The orb is a ring, turning while `.reading`, still once `.unanswered` or under Reduce Motion. The switch is an empty outline, the brightness pill is empty with a dash for its value, no mode is selected, the strips and pickers are flat, no scene or effect is marked, and there is no glow. The status dot pulses rather than take the old state's color. The controls are inert, so no press from the window or the panel reaches `togglePower` before the report. The hold above stays in `Light` for any caller that presses early. Going blank is instant. When the report lands, each part is inserted with the reported state, in the `Reveal` cascade from the orb down over about half a second, so the reveal never passes through the old state. Under Reduce Motion it is a 0.15 s fade. Each light's row in the panel and the lights sidebar reveals on its own, as the lights report one after another. A light that is unreachable keeps its alert and its last state instead. Measured in the app's log on the LCA012: reopening the panel reached `connected` 0.9 to 1.2 s after the reconnect began. Before any of this, the panel showed a lamp the phone had switched off as on, at full color, for that second, and a press then switched the dark lamp on. The next version drew the old state greyed out, which made a lit lamp look off on the dark background. In the app's log on the LCA012, the last state was on, the bulb reported on 0.8 s after the reopen, and the panel looked off in between.

A failed or malformed first read leaves the light unconfirmed. Only a valid read or notification can confirm it. A pairing refusal still leads to `.needsPairing`. A notification that arrives before the read finishes takes precedence over its reply.

`Light.firstReportTimeout` gives the bulb five seconds from the start of the read, even if the read never returns. This is a limit on how long a press can wait, not a measured Bluetooth timeout. A valid report or a change of connection cancels the timer. On expiry the light forgets the press and switches to `.noReport`. The link is still up, so the store has no reason to scan for it or poll it. A late report restores the controls without firing the press. Even a light with no previous state now offers Try again. Retrying drops the link first because it may still have a read in flight.

## LightStore (what the lights share)

```swift
@MainActor @Observable final class LightStore {
    private(set) var bluetooth: BluetoothAvailability   // .pending until the link reports
    private(set) var lights: [Light]                    // remembered, in the order they were added
    private(set) var discovered: [DiscoveredBulb]
    var nearby: [DiscoveredBulb] { get }                // discovered and not yet added
    private(set) var selection: LightTarget.ID?         // nil only while there are no lights
    var target: LightTarget? { get }                    // the selection resolved

    init(link: any BulbLink, defaults: UserDefaults? = .standard,
         idleDisconnectDelay: Duration = .seconds(30), sleep: ... = Task.sleep)

    func add(_ bulb: BulbID) -> Light                   // remembers, selects, and connects it
    func forget(_ bulb: BulbID)                         // disconnects, removes, moves the selection
    func select(_ id: LightTarget.ID)                   // ignored when it names nothing
    func target(for id: LightTarget.ID) -> LightTarget?
    func setInUse(_ inUse: Bool)                        // the idle disconnect hook, for every light
    func setDiscovering(_ discovering: Bool)            // true while the UI lists bulbs to add
}
```

The store owns waiting for Bluetooth. It asks the link to connect only after `.bluetooth(.on)`. Before that, `bluetooth` is `.pending` and every light is `.waitingForBluetooth`, which the window shows as "Starting Bluetooth…" or, while macOS's permission check is undetermined, "Waiting for Bluetooth access". A rebuilt app gets a new ad-hoc signature, and macOS re-checks Bluetooth permission on its next launch; that check can stay pending until the user answers. The link used to park the connect silently in that state while the store showed "Connecting…", with no timeout running, so the window could say "Connecting…" forever.

The link reports `.pending` at start and when Bluetooth resets, refuses `connect` while not powered on by reporting the bulb unreachable, and sends `cancelPeripheralConnection` only while powered on (CoreBluetooth rejects it otherwise with "API MISUSE"). A connect can race the power-off, because the store hears about it one event later. The store therefore ignores a drop reported while Bluetooth is not on, so the refusal cannot replace "Bluetooth is off" with "unreachable". Connection steps are logged under subsystem `app.achroma`, category `link`, each with the bulb's identifier: `log show --predicate 'subsystem == "app.achroma"' --last 5m`.

The selection is always valid while there are lights. `.all` needs two or more lights, and `.light(id)` needs a remembered light. `add` selects the new light. `forget` falls back to the first light that is left. The window and the menu bar panel share the one selection.

Memory: `UserDefaults` key `lights` holds the remembered bulbs and their names as JSON, and `selection` holds the selected target. The single-bulb app remembered one bulb under `rememberedBulb` and `rememberedBulbName`. When `lights` is absent the store starts from those two keys and leaves them in place, because a build of the older app reads them from the same defaults domain. `defaults: nil` remembers nothing, which the CLI uses.

`sleep` is injected so tests fire the target timeout, first report timeout, and idle delay by hand.

Connection lifetime: every light stays connected while the window or the menu bar panel is visible. All of them disconnect 30 s after both are closed, so the phone's Hue app can reach them. Scanning stops at the same moment. The app calls `setInUse(false)` when both close and `setInUse(true)` when either opens. Each light then sits in `.idle`, and an intent or `setInUse(true)` reconnects it. Nothing checks on a released light in the background, so the phone's Hue app can reach the bulbs until Achroma opens again. For that reason the menu bar icon does not show whether a light is on (see App below).

Stale link events around the release: a write the release cuts off leaves whatever was queued behind it for the app to send when it opens, instead of reconnecting for it. An intent that arrives while that write is still finishing reconnects at once, as any intent does. Each write carries the `connectToken` it went out under, so if the old write's failure comes after the new connection is up, it does not hold back the queue. On CoreBluetooth the failure comes first, because `end()` fails the write during the release (measured below), but the fake link can deliver it later.

A drop just before the release is the other way round. The write's failure, the drop, and the idle timer run as separate main actor tasks, and Swift does not promise their order: `end()` makes the failure ready to run first, and a task with a higher priority can still overtake it. So `release()` asks the link whether the session is up, and if it is, marks a write in flight on it as cut by the release. That write is given up when it fails, however many sessions come and go before then. Any other cut write was cut by a drop or by a reconnect to a silent or unpaired bulb, so it joins the queue and waits for the app. An unreachable light also settles on `.idle`, so that a failure arriving after the release does not reconnect it.

The link gives each new connection attempt a token, including an attempt it refuses immediately. It returns that token to the light and includes it with every ready event, notification and drop. After a quick reopen the new connection can already be up while the old events wait in the stream. `LightStore` ignores events whose token differs from the light's `connectToken`. Only the new connection can start a read, decide a held toggle or cancel it. The store also checks `isReady` before accepting a ready event or notification, since the latest session can end before the store reads either one.

A late disconnect with `.unreachable` or `.other` leaves a released light in `.idle`. Marking it unreachable would let the failed write reconnect the bulb to send queued changes. A pairing refusal still puts the light in `.needsPairing`.

Measured on the LCA012 (software 1.164.2, read from its Device Information service) with `achroma-probe` on 2026-12-15, six rounds of each case, 65 of 66 runs passing. A case passes only if the race it names happened: the write or read failed as unreachable after the release's disconnect, and the intent came while the cut write was in flight or after it failed, as named.

- A release 0 or 20 ms after a write went out cut that write. The light stayed idle with no connect for 6 s, and the intent queued behind it reached the bulb when the app reopened: 12 of 12.
- At 80 ms the first write had its answer, after 52 to 58 ms, and the release cut the queued write 24 to 33 ms after it went out. Nothing was queued behind it, so the reopen sent nothing. The light stayed idle in 6 of 6. The bulb had applied the cut write in 3 of 6: `end()` loses the answer, not always the write. Of the queued writes this case cut, over this run and an earlier one, the 4 cut 2 to 25 ms after they went out were lost, and the 5 cut 26 to 33 ms after were applied. That fits a write waiting for the next connection event, an inference that was not measured. The writes cut in the 0 and 20 ms cases have no observed fate, because the queued write that follows sets the same field. The light counts a cut write as lost either way and shows the last report until the first read after the reopen. In one later run the first write was still unanswered at 80 ms, and the release cut it instead, as in the 0 and 20 ms cases.
- An intent sent while the cut write was still in flight on the light, before its failure was read, reconnected at once from `enqueue` and reached the bulb: 6 of 6.
- An intent sent 50 ms after the cut write's failure reconnected and reached the bulb in 5 of 6. In the sixth, the bulb answered the reconnect's write with ATT error 128, and its first read with 18 bytes that are not a state report (`01000000798490a1f6a9c9ce825ad95eac42`). The light switched to `.noReport` at the 5 s limit, as designed, and the next retry connected and read normally. No other probe run that day showed it.
- A reopen 0, 10, 100 or 500 ms after the release took up the new connection and settled: 24 of 24.
- A release during the first read, then a reopen 0 or 50 ms later, cut that read and settled on the new connection: 12 of 12.

The link failed each of the 30 cut writes within 1 ms of the release's disconnect. Answered writes took a median of 59 ms (65 writes, 33 to 121 ms). After a 0 ms reopen, the store read the old connection's drop, and for a cut first read its failure, after the new connect began, in 6 of 6 each. That order comes from the probe's reopen running on the main actor before the store's event loop reads what the link had already queued, not from the bulb. It is still the order the token check exists for, produced by the real link.

## LightTarget (what the controls act on)

```swift
@MainActor struct LightTarget: Identifiable {
    enum ID: Hashable, Codable { case all, light(BulbID) }
    let id: ID
    let lights: [Light]                           // one light, or every light for .all; never empty
    var displayed: LightState? { get }
    var isSettled: Bool { get }

    func setPower(_ on: Bool)                     // every member
    func togglePower()                            // one light: Light.togglePower; several: off if any is on, else on
    func apply(_ scene: LightScene)               // every member
    func retry()                                  // every member
    func setBrightness(_ value: Brightness)       // members that are on, or every member when none is
    func setColor(_ color: LightColor)            // same
    func startEffect(_ effect: Effect, speed: UInt8)   // same
    func stopEffect()                             // same
}
```

A single light is a target with one member, and there is one code path. With one member, "the members that are on, or every member when none is" is always that light, so the rules reduce to the single-bulb behavior.

For several members, `displayed` is on when any member is on. Its brightness is the mean of the members that are on, or of all members when none is. Its color and effect come from the first member that is on, and the effect shows only when every member that is on runs the same one. A brightness, color, or effect change leaves a light that is off alone. Power and scenes reach every light.

Each member gets its own write. The writes are not synchronized, so the lights of a group change one after another, as fast as each bulb answers.

## What was never run on real hardware

One LCA012 bulb exists. Everything that needs a second bulb is proven only on the fake link in the tests and on `SimulatedLink`:

- two sessions open at once in CoreBluetooth, and how many macOS holds reliably
- scanning while one bulb is connected and another is not
- sharing one scan after failed retries, including staggered retries with one report per bulb per scan. Only the fake link tests cover the scan counts
- reconnecting an unreachable light when its bulb is seen again, after a switch at the wall or a walk out of range: whether CoreBluetooth stops reporting a bulb after a failed connect to it within one scan, which the restarted scan covers, and whether an automatic try can raise a pairing prompt after the bond was lost
- two pairing prompts when two unbonded bulbs connect together
- the order in which the lights of a group change
- bulbs that are not color bulbs: every light is treated as a color light

`achroma-probe` ran the idle release races on the one bulb (see the measurements after the release rules). CoreBluetooth fails a cut-off read or write during the release and swallows its answer to a requested disconnect, so these orders never came up there and are proven only on the fake link:

- a late drop with an error, before or after the cut-off write fails
- a new connection up before the old write fails
- a drop just before the release, with the write's failure arriving before or after it
- a write cut twice, which the light gives up
- a newer press sent with a cut write, then cut itself, which gets its own second try
- a second release before the write the first one cut has failed
- a late reply, rather than a failure, to a first read from an earlier connection
- ready events and notifications buffered across a release and a quick reopen. On the bulb, only the release's own drop and the cut read's failure were still unread when the reopen began
- a failed or missing first report, and a retry with a read still outstanding. A malformed first report came up once, by chance (see the measurements)

The loading look of a reopened light, and the cascade that reveals its state, were checked only on `SimulatedLink`: in the `panel-1-light-reading` and `window-1-light-reading` snapshots, and in frames of the reveal taken from a scratch build. They were not watched on the LCA012, and the Reduce Motion fade was not watched at all.

## Scenes

```swift
struct LightScene: Codable, Identifiable {
    var id: UUID
    var name: String
    var patch: ScenePatch     // isOn, brightness, look: .color(LightColor) or .effect(RunningEffect)
}

struct SceneStorage { func load() -> [LightScene]; func save(_ scenes: [LightScene]) }
```

Named `LightScene` rather than `Scene` because AchromaUI imports SwiftUI, whose `Scene` protocol appears in `var body: some Scene`. A color look also stops any running effect.

Stored as JSON in `UserDefaults`. First launch seeds Reading, Wind down, Focus, Night light, and Candlelight.

## App (AchromaUI and Achroma targets)

`Main` is the only file of the Achroma executable. Everything else lives in the AchromaUI library, which the tests import. What `Main` calls across that boundary has `package` access.

```swift
@main enum Main { static func main() }            // --snapshot renders and exits; anything else starts AchromaApp

struct AchromaApp: App {
    @State var store = Launch.makeStore()         // CoreBluetoothLink, or SimulatedLink for --simulate
    var body: some Scene {
        Window("Achroma", id: "main") { MainWindow() }
        MenuBarExtra { MenuPanel() } label: { Image(systemName: "lightbulb") }
            .menuBarExtraStyle(.window)
        Settings { SettingsView() }               // Cmd+,: the "Open at login" toggle
    }
}
```

The menu bar icon is a fixed `lightbulb` and does not show whether a light is on. Keeping that current while the app is released needs each bulb's state without holding the bulb. The one bulb measured does not advertise it: on 2026-12-08 the Desk lamp's `FE0F` service data stayed `021cffff02032f386cb4` across on, off, and brightness changes, read by a CoreBluetooth scan after each `achroma-cli` write, on an LCA012 with software 1.164.2 (read from its Device Information service). Other models and firmware were not tried. The only other source is a connection, and connecting on a timer holds the bulb away from the phone's Hue app.

Views read `store.target`, `store.lights`, and `store.bluetooth`, and call intents on a `LightTarget`. `Presentation` decides the name, the status line, the alert, and what fills the controls area for a target, in one place. No view imports CoreBluetooth.

With one light the window and the panel are the single-bulb interface. From two lights on:

- The window still shows one target at a time: the selected light's orb, or for "All lights" a bouquet, one orb per light overlapping inside the footprint of one orb, where the lights that are on blend as light does. Picking another target cross-fades the orb in place.
- The lights sidebar on the left is where the other targets are. It lists every target with its level, selects one, and adds a light. It opens on the window's left edge, so the controls do not move. It starts closed with one light and open once there is a second, until the user opens or closes it. Forgetting a light is in its row's context menu and in the pairing message.
- The menu bar panel lists every target with its own switch above the controls.

A scene, or another target picked in the lights sidebar or the panel, carries the controls to their new values with `Motion.glide`, a 0.5 s ease-out, instead of jumping, and the brightness percent rolls its digits. Only those intents run inside the animation, so a drag, a key press, or a report from the bulb still lands at once, and a knob never lags the pointer. Under Reduce Motion the values jump. Only a scene applied in the panel was watched, on `SimulatedLink`, in a screen recording from a scratch build. The window and a change of target were not watched.

The window and the panel each apply `StillOffScreen` to all of their content. It reads that window's or panel's own visibility to skip fades off screen. Pausing ticks alone still lets a bulb update start a fade. For hidden views, the modifier clears the animation on the SwiftUI transaction and sets `disablesAnimations` so controls cannot add one. The views still receive the new state.

A `LightLook` says how a light looks: whether it is on, how strongly it glows, and what colors it. It names a running effect instead of sampling its color, so it is the same value for as long as the effect plays, and no view that draws it runs again. `LivePaint` turns a look into a rectangle of live color, and every part in that color is cut out of one: the orb, its shadows, the glow, the brightness pill, the power switch, and the dots beside the status and the lights.

- One effect, on one light or on every light that is on at the same speed, plays as a Core Animation loop, by the same `EffectView` as the effect previews below. The app does no work per frame.
- A mix, such as two lights on different effects or one of two on an effect, has no one loop to play. It is sampled on a `Clock` 30 times a second, or once under Reduce Motion.
- A still color is drawn once. The orb blends its white highlight into a still color with SwiftUI's own gradient, which is perceptual. Over a color that moves the highlight is a white overlay, whose falloff was fitted to that gradient over the loops of the effects. It stays 6/255 off on average and 29/255 at worst.

Until 2026-12 the whole window sat in one clock that sampled the color. Measured in a release build on an M4 Pro, macOS 27.2, `--simulate 1`, window in front, five interleaved runs per side: Candle took 38.2% of a core (36.6% to 43.1%) and Prism 33.4% (32.1% to 36.8%). As loops both take 0.0% (0.0% to 0.1%). All three simulated lights with one on Candle, a mix, went from 39.0% to 31.7%. Ticking only the orb, the glow, the pill, and the dot was tried first and still took 32.6%, against 43.5% for the whole window in the same runs: SwiftUI walks and lays out the whole window for a change of one color, so the cost is per tick and not per part.

Two rules keep the loops cheap and in place:

- Cut live paint with `cut` or a gradient mask, not with `clipShape`. Core Animation draws a vector clip again on every frame of the loop. A `clipShape(Capsule())` around the brightness pill cost the window server about 50 ms of GPU time a second, more than every other part together. `cut` draws the shape into a bitmap once. With it, the window server spends about 7 ms of GPU time a second more than it did with the clock while Candle plays (median 104 against 97, higher in 8 of 8 paired rounds). With no effect playing the two are the same (83 against 82), nearly all of it from the effect previews, and a closed window costs nothing. Measure GPU time on a quiet desktop: anything else that moves on screen hides most of it. Limiting the loops to 30 frames a second with `preferredFrameRateRange` was tried and did not lower it reliably.
- Lay an `NSView` over a SwiftUI view instead of placing it in the layout. It brings a text baseline of its own, which pushed the window's status line 6 points down whenever an effect ran.

Animations that run on their own clock, the live color of a mix of effects, the pulsing ring of a state on its way, and the turning ring of a light whose report is on its way, go through `Clock`, `Pulse`, and `Spin` in `Controls/Clock.swift`. They stop while their window or panel is off screen, which `Presence` hears from `WindowBridge` and passes down as the `isOnScreen` environment value. SwiftUI keeps a closed window's views, and a `TimelineView` knows nothing of the window, so before this a running effect redrew a closed, hidden, or covered window 30 times a second for as long as the app ran: 25% of a core in an installed app found running for 5 days with no window on screen, and 14% to 39% with `--simulate`, closed, hidden, or covered.

The effect previews are Core Animation loops too. Each `EffectDot` hands its effect's `previewLoop`, one period of `preview(at:)` sampled 60 times per second of effect time, to Core Animation as keyframe animations on the dot's color and glow that repeat forever, timed so the dot agrees with the orb. The loop runs in effect seconds, and the dot's layer runs at the effect rate with its time set to where the effect clock is, so a change of speed only retimes the layer: 0.15 ms per step of the speed slider for all 12 dots in a release build, against about 25 ms when every step added the loops again. Adding the 12 loops when the dots first appear still takes about 28 ms, once. A layer's speed is a `Float`, so `EffectClock.rate` rounds to one and the orb runs at exactly the dot's rate; at the unrounded rate a Sparkle dot drifted 20/255 off the orb in a week. The layer's begin time is set to the moment the clock was read; left alone, Core Animation starts counting when the transaction commits, and a commit 250 ms late left a Prism dot 37/255 behind the orb. Core Animation's clock also stops while the Mac sleeps, and setting the time moves only the effect clock, so each dot retimes its layer on `NSWorkspace.didWakeNotification` and `NSSystemClockDidChange`. Otherwise a Prism dot would sit 162/255 off the orb after a 23-minute sleep, a figure found by moving the wall clock in a test, not by sleeping the Mac. The window server plays them and the app does no work per frame. Ticking the dots from a `Clock` at 20 Hz re-laid out and redrew the whole window on every tick, and one dot cost about what twelve did: on `--simulate 3` with the window in front, 22% to 28% of a core for twelve dots and 20% to 24% for one, and 29% to 48% for twelve in a 1880 by 1049 window. As loops they measure 0.0% to 0.3% in that window, and 0.0% with it closed, so they do not watch `isOnScreen`. A loop agrees with the orb only if its length is a period the preview really repeats after. Every preview is exactly periodic: a sum of sines repeats after 2π over the largest frequency all of them are whole multiples of, so Candle's 7, 13.3, and 23.1 per second repeat every 2π/0.7 s. `previewPeriod` lists those periods, the samples are spread evenly over exactly one, and `PreviewLoopTests` checks that wrapping the clock by the period leaves every preview's color unchanged, today's clock included. An earlier table of lengths that merely came back close on the 20 Hz grid drifted from the clock, and a Sparkle dot showed a color up to 79/255 away from the orb's at the same moment. Core Animation blends between samples in straight lines, and `PreviewLoopTests` also plays each loop that way and requires it to stay within 2/255 of the preview; at 20 samples a second Sparkle's flash peaked between samples and played 15/255 dimmer than the orb's. Sunrise and Sunset jump from one end of their ramp to the other at the end of each pass, Sunrise from bright to dark and Sunset from dark to bright, and the loop blends that jump over one sample, about 15 ms at the default speed.

Use `Clock` for anything computed per frame and a Core Animation loop for colors known in advance. `scripts/check.sh lint` rejects a `TimelineView`, `phaseAnimator`, `keyframeAnimator`, or `repeatForever` outside `Clock.swift`, and a `CA…Animation`, `CAAnimationGroup`, `CATransition`, or `CADisplayLink` outside `Controls/EffectDot.swift`. It matches the names, so an implicit layer animation passes it and a comment naming one fails it.

An earlier version put every target on the stage as a row of small orbs around the selected one. It was removed: the row got crowded from six lights, its names had to move with it, and it was a second switcher for a choice the sidebar already makes.

Two launch modes exist for working on the interface without bulbs. Neither touches Bluetooth or the app's real settings.

- `swift run Achroma --simulate [n]` runs the interface on `SimulatedLink` with n remembered lights (3 by default) and two more nearby to add.
- `swift run Achroma --snapshot <dir>` draws the window and panel into PNG files and exits without showing a window. Render the base and head with the same display settings. A snapshot leaves out Core Animation filters, such as a blur or `colorMultiply` on a layer, so check those on screen. The effect dots draw their still frame, because a snapshot draws layers without running their animations, so they no longer make two runs of the same binary differ. Before the dots moved to Core Animation, the windows with effect dots differed between runs.

## Open at login

`LoginItem` wraps `SMAppService.mainApp`. The Settings window shows what macOS reports and stores nothing, because the user can also remove the entry under System Settings > General > Login Items. The app first asks when the Settings window opens, and from then on each time the app becomes active, which covers coming back from System Settings. It never asks at launch (measured: no query reaches `backgroundtaskmanagementd` until Settings opens).

### Starting without the window

macOS launches a login item with an `oapp` Apple event whose `keyAEPropData` is `keyAELaunchedAsLogInItem`. The event is current in `applicationDidFinishLaunching` and not earlier: in `applicationWillFinishLaunching` there is no current event yet. When it carries that mark, `AppDelegate` closes the main window and the app stays in the menu bar. `Presence` starts as not in use, so the store goes to `.idle` when Bluetooth comes up and does not connect until the panel or the window opens.

The macOS 27 bundle reports `minos 27.0` and `sdk 27.0` in `xcrun vtool -show-build`. With three simulated bulbs, a normal launch showed one main window and a launch with the login-item event showed none. This checks the event path without registering a login item or logging out.

The explicit close dates from the macOS 14 deployment target. A test binary stamped `sdk 14.0` opened a window on a login launch; the same source stamped `sdk 27.2` did not. On the old build, how the window was closed determined whether it appeared. Each row was measured by polling the window server about every 7 ms:

| Close | Time on screen |
|---|---|
| `close()` | about 250 ms, the close animation |
| `orderOut(nil)`, then `close()` | about 250 ms |
| `animationBehavior = .none`, then `close()` | never listed |
| close from `NSWindow.didBecomeKeyNotification` | stays open, SwiftUI shows it again |

Opening the app again while it runs sends a reopen event. On the old build, SwiftUI did not bring a closed `Window` back. `applicationShouldHandleReopen` shows the main window when it is closed. It does not go by AppKit's `hasVisibleWindows`, because an open Settings window counts as one. The panel's "Open Achroma" uses `openWindow`.

`AppDelegate` keeps the app in the Dock and app switcher while the main window or Settings is open. It tracks closes separately from `Presence`: minimizing, hiding, or covering a window does not close it. When only the menu bar item remains, the delegate switches the app's activation policy to `.accessory`. Opening an ordinary window restores `.regular`.

With Achroma quit, run `swift scripts/launch-as-login-item.swift dist/Achroma.app` to send the login-item event to the bundle. This checks how the app handles the event without logging out. A real logout and login has not been tested.

### The login item

Measured on macOS 27.2 with an ad-hoc signed bundle:

- `register()` works with an ad-hoc signature, and the status becomes `.enabled`.
- An app that has never registered reports `.notFound`, not `.notRegistered`. Both mean off.
- macOS keeps one entry per bundle identifier, not per path. A second copy of the app at another path reads `.enabled` and can unregister the entry.
- Each status read or registration repoints the entry at the copy that asked. `backgroundtaskmanagementd` logs it as `_bundleURLForAuditToken: updating item … URL to: …`. This is why the app never asks before Settings is opened: a development build in `dist/` that never opens Settings leaves the installed copy's entry alone, and opening Settings in the installed copy points the entry back at it.
- Replacing the bundle at the same path, as `scripts/install.sh` does, keeps the status `.enabled` although the new build has a different signature.

To read the system's side: `log show --predicate 'subsystem == "com.apple.backgroundtaskmanagement"' --last 5m`. The app logs each change under subsystem `app.achroma`, category `login`. `sfltool dumpbtm` prints the stored entry, but it asks for an administrator password.
