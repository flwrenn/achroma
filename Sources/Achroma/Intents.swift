import BulbKit

/// The window and the panel call the same intents. Touching a control while the light is off turns it on.
@MainActor
extension LightTarget {
    var name: String { Presentation.name(id, light: lights.first?.name) }

    var onCount: Int { lights.count { $0.displayed?.isOn == true } }

    /// Whether every member shows the scene. The aggregate state leaves out the members that are off, and a member
    /// that has not reported yet shows nothing.
    func shows(_ scene: LightScene) -> Bool {
        lights.allSatisfy { $0.displayed.map(scene.isShown) ?? false }
    }

    /// Connects again to the members that could not be reached. A member that needs pairing is left alone: retrying
    /// it drops its link to ask for pairing again, which only the pairing message should start.
    func retryUnreachable() {
        for light in lights where light.connection == .unreachable { light.retry() }
    }

    func adjustBrightness(_ value: Brightness) {
        turnOnIfOff()
        setBrightness(value)
    }

    func adjustColor(_ color: LightColor) {
        turnOnIfOff()
        setColor(color)
    }

    func toggleEffect(_ effect: Effect) {
        if displayed?.effect?.effect == effect {
            stopEffect()
        } else {
            turnOnIfOff()
            startEffect(effect, speed: displayed?.effect?.speed ?? Effect.defaultSpeed)
        }
    }

    private func turnOnIfOff() {
        if displayed?.isOn == false { setPower(true) }
    }
}

@MainActor
extension LightStore {
    /// Everything that can be selected: all lights first once there are two, then each light.
    var targets: [LightTarget] { ([.all] + lights.map { .light($0.id) }).compactMap(target(for:)) }
}
