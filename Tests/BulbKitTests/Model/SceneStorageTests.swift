import Foundation
import Testing

@testable import BulbKit

struct SceneStorageTests {
    let defaults: UserDefaults = {
        let name = "SceneStorageTests-\(UUID())"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }()

    @Test func firstLoadSeedsTheFiveScenes() {
        let names = SceneStorage(defaults: defaults).load().map(\.name)
        #expect(names == ["Reading", "Wind down", "Focus", "Night light", "Candlelight"])
    }

    @Test func savedScenesLoadBack() {
        let storage = SceneStorage(defaults: defaults)
        let scene = LightScene(
            name: "Red", patch: ScenePatch(brightness: Brightness(raw: 200)!, look: .color(.xy(x: 0.675, y: 0.322))))
        storage.save([scene])
        #expect(SceneStorage(defaults: defaults).load() == [scene])
    }

    @Test func colorSceneStopsARunningEffect() {
        let patch = ScenePatch(brightness: Brightness(raw: 254)!, look: .color(.white(Mireds(250)!))).lightPatch
        #expect(
            patch
                == LightPatch(isOn: true, brightness: Brightness(raw: 254)!, color: .white(Mireds(250)!), effect: .stop)
        )
    }
}
