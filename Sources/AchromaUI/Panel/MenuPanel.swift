import AppKit
import BulbKit
import SwiftUI

struct MenuPanel: View {
    let scenes: [LightScene]
    @Environment(LightStore.self) private var store
    @Environment(Presence.self) private var presence
    @Environment(\.openWindow) private var openWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The mode the user picked over the light's own. `nil` follows the light, so the mode shown never lags its state:
    /// a reveal draws the reported mode at once.
    @State private var pickedMode: LightMode?
    @State private var scenesOpen = false
    @State private var effectsOpen = false

    var body: some View {
        let presentation = Presentation(store: store)
        LightTimeline(target: store.target) { look in
            VStack(alignment: .leading, spacing: 0) {
                switch presentation.stage {
                case let .controls(state):
                    controls(state, look, name: presentation.name, readout: presentation.readout)
                case .choose, .add:
                    BulbChooser(compact: true)
                case let .message(message):
                    // The panel has no other way to another light, so the rows stay above what ails this one.
                    if store.lights.count > 1, message.concernsTarget {
                        targetRows
                        Theme.hairline.frame(height: 1).padding(.top, 8).padding(.bottom, 12)
                    }
                    StageMessageView(message: message, presentation: presentation, compact: true)
                }
                if let hint = presentation.pairingHint, case .controls = presentation.stage {
                    Text(hint)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 4)
                        .padding(.top, 10)
                }
                // The status shares the footer row so a passing "Connecting…" does not resize the panel.
                HStack(spacing: 8) {
                    if !presentation.isQuiet {
                        StatusLabel(text: presentation.status, tone: presentation.tone, look: look)
                            .padding(.leading, 4)
                    }
                    Spacer(minLength: 0)
                    // The message stage carries its own Try again; this one is for controls kept on screen.
                    if presentation.alert != nil, case .controls = presentation.stage {
                        TextLink(title: "Try again") { store.target?.retryUnreachable() }
                            .fixedSize()
                    }
                    TextLink(title: "Open Achroma", action: openMainWindow)
                        .fixedSize()
                }
                .padding(.top, 10)
                .overlay(alignment: .top) { Theme.hairline.frame(height: 1) }
                .padding(.top, 6)
            }
            .padding(EdgeInsets(top: 12, leading: 14, bottom: 8, trailing: 14))
            .frame(width: 320)
            .glow(look, presentation.readout, spread: .panel)
            .background(Theme.base)
        }
        .foregroundStyle(Theme.text)
        .fontDesign(.rounded)
        .preferredColorScheme(.dark)
        .background(WindowBridge(onVisibilityChange: { presence.panelVisible = $0 }))
        .environment(\.isOnScreen, presence.panelVisible)
        .onAppear { pickedMode = nil }
        .onChange(of: store.target?.displayed.map { LightMode($0.color) }) { pickedMode = nil }
    }

    /// Each target row reveals its state on its own, as the lights report one after another.
    private func controls(_ state: LightState, _ look: LightLook, name: String, readout: Readout) -> some View {
        let mode = pickedMode ?? LightMode(state.color)
        return VStack(alignment: .leading, spacing: 0) {
            if store.lights.count > 1 {
                targetRows
                Theme.hairline.frame(height: 1).padding(.top, 8)
            } else {
                HStack(spacing: 11) {
                    Orb(look: look, size: 32, name: name) { store.target?.togglePower() }
                    Text(name)
                        .font(.system(size: 14, weight: .semibold))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    PowerSwitch(isOn: state.isOn, look: look) { store.target?.togglePower() }
                }
                .readout(readout)
            }
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    BrightnessPill(brightness: state.brightness, look: look, height: 32) {
                        store.target?.adjustBrightness($0)
                    }
                    ReadoutText(text: Describe.percent(state.brightness))
                        .contentTransition(.numericText(value: Double(state.brightness.raw)))
                        .font(.system(size: 12))
                        .monospacedDigit()
                        .foregroundStyle(Theme.secondary)
                        .frame(minWidth: 30, alignment: .trailing)
                }
                .padding(.top, 12)
                ModePicker(selection: Binding(get: { mode }, set: { pickedMode = $0 }), compact: true)
                    .padding(.top, 12)
                ZStack {
                    switch mode {
                    case .color:
                        HueStrip(state: state, height: 20, thumbSize: 18) { store.target?.adjustColor($0) }
                            .transition(.modeSwap(reduceMotion: reduceMotion))
                    case .white:
                        TemperatureStrip(state: state, height: 20, thumbSize: 18) { store.target?.adjustColor($0) }
                            .transition(.modeSwap(reduceMotion: reduceMotion))
                    }
                }
                .animation(Motion.modeSwitch(reduceMotion: reduceMotion), value: mode)
                .padding(.top, 10)
                disclosure("Scenes", isOpen: $scenesOpen) {
                    SceneList(scenes: scenes, compact: true, isShown: { store.target?.shows($0) ?? false }) {
                        let scene = $0
                        withAnimation(Motion.glide(reduceMotion: reduceMotion)) { store.target?.apply(scene) }
                    }
                }
                .overlay(alignment: .top) { Theme.hairline.frame(height: 1) }
                .padding(.top, 12)
                disclosure("Effects", isOpen: $effectsOpen) {
                    EffectsSection(
                        state: state, compact: true, toggle: { store.target?.toggleEffect($0) },
                        setSpeed: { store.target?.startEffect($0.effect, speed: $1) })
                }
            }
            .opacity(readout != .known || state.isOn ? 1 : 0.5)
            .animation(Reveal.orb.animation(to: readout, reduceMotion: reduceMotion), value: readout)
            .readout(readout)
        }
    }

    /// One row per target, all lights first. The orb and the name select it; the switch turns it on or off
    /// without selecting it.
    private var targetRows: some View {
        VStack(spacing: 0) {
            ForEach(store.targets) { target in
                let selected = target.id == store.selection
                HStack(spacing: 10) {
                    Button {
                        withAnimation(Motion.glide(reduceMotion: reduceMotion)) { store.select(target.id) }
                    } label: {
                        HStack(spacing: 10) {
                            TargetFace(target: target, size: 22).reportsOrbCenter(selected)
                            Text(target.name)
                                .font(.system(size: 14, weight: selected ? .semibold : .regular))
                                .foregroundStyle(selected ? Theme.text : Theme.secondary)
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(.vertical, 2)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Show \(target.name)")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    if let blocked = Presentation.rowBlock(target.lights.map(\.connection)) {
                        // A switch here would take a press it cannot send. Choosing the row shows how to pair.
                        Text(blocked).font(.system(size: 12)).foregroundStyle(Theme.secondary)
                    } else {
                        LightTimeline(target: target) { look in
                            PowerSwitch(isOn: look.isOn, look: look, label: target.name) { target.togglePower() }
                        }
                        .readout(Readout(target))
                    }
                }
                .padding(.vertical, 5)
                .padding(.horizontal, 6)
                .background(RoundedRectangle(cornerRadius: 9).fill(selected ? Theme.segment : .clear))
            }
        }
        .padding(.horizontal, -6)
        .padding(.top, -4)
    }

    private func disclosure<Content: View>(_ title: String, isOpen: Binding<Bool>, @ViewBuilder content: () -> Content)
        -> some View
    {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(reduceMotion ? nil : Theme.ease) { isOpen.wrappedValue.toggle() }
            } label: {
                HStack {
                    Text(title).font(.system(size: 13, weight: .medium))
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.secondary)
                        .rotationEffect(.degrees(isOpen.wrappedValue ? 90 : 0))
                }
                .padding(.vertical, 7)
                .padding(.horizontal, 4)
            }
            .buttonStyle(HoverRow())
            .accessibilityValue(isOpen.wrappedValue ? "Expanded" : "Collapsed")
            if isOpen.wrappedValue {
                content().transition(.opacity)
            }
        }
        .padding(.top, 4)
        .clipped()
    }

    private func openMainWindow() {
        openWindow(id: "main")
        NSApp.activate()
    }
}
