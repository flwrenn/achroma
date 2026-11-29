import BulbKit

/// The window and the panel call the same intents. Touching a control while the light is off turns it on.
///
/// A decision that reads the light's state goes through `whenCurrent`, because right after the app reopens the
/// state on screen is the one from before the bulb was released. The values a control sets are sent at once.
@MainActor
extension LightStore {
    func togglePower() {
        whenCurrent { self.setPower(!(self.displayed?.isOn ?? false)) }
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
        whenCurrent {
            if self.displayed?.effect?.effect == effect {
                self.stopEffect()
            } else {
                self.turnOnIfOff()
                self.startEffect(effect, speed: self.displayed?.effect?.speed ?? Effect.defaultSpeed)
            }
        }
    }

    private func turnOnIfOff() {
        whenCurrent { if self.displayed?.isOn == false { self.setPower(true) } }
    }
}
