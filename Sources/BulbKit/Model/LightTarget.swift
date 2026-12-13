import Foundation

/// What the controls act on: one light, or every light at once.
@MainActor
public struct LightTarget: Identifiable {
    public enum ID: Hashable, Sendable, Codable {
        case all
        case light(BulbID)
    }

    public nonisolated let id: ID
    /// One light, or every light for `.all`. Never empty.
    public let lights: [Light]

    /// One light: its displayed state. Several: on if any member is on, brightness the mean of the members that are
    /// on (of all members when none is), color and effect of the first member that is on (the first member when none
    /// is), the effect only when every member that is on runs the same one. `nil` until a member has a state.
    public var displayed: LightState? {
        let states = lights.compactMap(\.displayed)
        let on = states.filter(\.isOn)
        let shown = on.isEmpty ? states : on
        guard let lead = shown.first else { return nil }
        let mean = (Double(shown.reduce(0) { $0 + Int($1.brightness.raw) }) / Double(shown.count)).rounded()
        let sameEffect = on.allSatisfy { $0.effect?.effect == lead.effect?.effect }
        return LightState(
            isOn: !on.isEmpty, brightness: Brightness(clamping: Int(mean)), color: lead.color,
            effect: sameEffect ? lead.effect : nil)
    }

    public var isSettled: Bool { lights.allSatisfy(\.isSettled) }
    /// Some member shows a state its bulb has not confirmed on the present connection.
    public var isUnconfirmed: Bool { lights.contains(where: \.isUnconfirmed) }

    public func setPower(_ on: Bool) { for light in lights { light.setPower(on) } }

    /// Switches the target to the opposite of its present state. One light decides for itself, holding the press
    /// until its bulb has reported when the state on screen may be stale. Several go off together when any is on,
    /// and on together when none is, decided on what is displayed.
    public func togglePower() {
        if lights.count == 1 { lights[0].togglePower() } else { setPower(!(displayed?.isOn ?? false)) }
    }
    public func apply(_ scene: LightScene) { for light in lights { light.apply(scene) } }
    public func retry() { for light in lights { light.retry() } }

    /// Connects again to the members that could not be reached. A member that needs pairing is left alone: retrying
    /// it drops its link to ask for pairing again, which only the pairing message should start.
    public func retryUnreachable() {
        for light in lights where light.connection == .unreachable || light.connection == .noReport { light.retry() }
    }

    public func setBrightness(_ value: Brightness) { for light in lit { light.setBrightness(value) } }
    public func setColor(_ color: LightColor) { for light in lit { light.setColor(color) } }
    public func startEffect(_ effect: Effect, speed: UInt8) {
        for light in lit { light.startEffect(effect, speed: speed) }
    }
    public func stopEffect() { for light in lit { light.stopEffect() } }

    /// The members a brightness, color, or effect change reaches: those that are on, or every member when none is.
    private var lit: [Light] {
        let on = lights.filter(\.isHeadedOn)
        return on.isEmpty ? lights : on
    }
}
