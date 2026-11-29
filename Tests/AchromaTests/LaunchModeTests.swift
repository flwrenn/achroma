import BulbKit
import Testing
@testable import Achroma

struct LaunchModeTests {
    @Test func noFlagStartsTheApp() {
        #expect(LaunchMode(arguments: ["Achroma"]) == .app)
        #expect(LaunchMode(arguments: ["Achroma", "-NSDocumentRevisionsDebugMode", "YES"]) == .app)
    }

    @Test func simulateTakesTheNumberOfLightsAndDefaultsToThree() {
        #expect(LaunchMode(arguments: ["Achroma", "--simulate"]) == .simulate(lights: 3))
        #expect(LaunchMode(arguments: ["Achroma", "--simulate", "6"]) == .simulate(lights: 6))
        #expect(LaunchMode(arguments: ["Achroma", "--simulate", "0"]) == .simulate(lights: 0))
        #expect(LaunchMode(arguments: ["Achroma", "--simulate", "-2"]) == .simulate(lights: 0))
        #expect(LaunchMode(arguments: ["Achroma", "--simulate", "many"]) == .simulate(lights: 3))
    }

    @Test func snapshotTakesItsDirectoryAndWinsOverSimulate() {
        #expect(LaunchMode(arguments: ["Achroma", "--snapshot", "/tmp/out"]) == .snapshot(directory: "/tmp/out"))
        #expect(LaunchMode(arguments: ["Achroma", "--simulate", "2", "--snapshot", "out"]) == .snapshot(directory: "out"))
    }

    @Test func snapshotWithoutADirectoryIsStillASnapshotSoTheAppNeverStartsByMistake() {
        #expect(LaunchMode(arguments: ["Achroma", "--snapshot"]) == .snapshot(directory: nil))
        #expect(LaunchMode(arguments: ["Achroma", "--snapshot", "--simulate"]) == .snapshot(directory: nil))
    }
}

@MainActor
struct SimulationTests {
    @Test func simulatedLightsAreNamedAndLookDifferentWithOneOff() {
        let lights = Simulation.lights(5)
        #expect(lights.map(\.name) == ["Desk lamp", "Bedside", "Shelf", "Light 4", "Light 5"])
        #expect(Set(lights.map(\.state)).count == 5)
        #expect(lights.map(\.state.isOn) == [true, false, true, true, true])
        #expect(Set(lights.map(\.id)).count == 5)
    }

    @Test func aSimulatedStoreRemembersTheLightsSelectsTheFirstAndLeavesTwoBulbsNearby() async {
        let store = Simulation.store(lights: 3, defaults: nil, connectDelay: .zero)
        #expect(store.lights.count == 3)
        #expect(store.selection == store.lights.first.map { .light($0.id) })

        for _ in 0..<2000 where !store.lights.allSatisfy({ $0.connection == .connected && $0.reported != nil }) {
            try? await Task.sleep(for: .milliseconds(1))
        }
        #expect(store.lights.map(\.name) == ["Desk lamp", "Bedside", "Shelf"])
        #expect(store.lights.map { $0.reported?.isOn } == [true, false, true])
        #expect(store.nearby.map(\.name) == ["Floor lamp", "Hue white lamp"])
    }
}
