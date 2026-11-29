import BulbKit

/// The window and the panel call the same intents. Touching a control while the light is off turns it on.
@MainActor
extension LightTarget {
    var name: String { Presentation.name(id, light: lights.first?.name) }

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
