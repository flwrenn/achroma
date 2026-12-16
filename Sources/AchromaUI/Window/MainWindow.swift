import AppKit
import BulbKit
import SwiftUI

struct MainWindow: View {
    let scenes: [LightScene]
    @Environment(LightStore.self) private var store
    @Environment(Presence.self) private var presence
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("sidebarOpen", store: Launch.defaults) private var scenesOpen = true
    @AppStorage("lightsSidebarOpen", store: Launch.defaults) private var lightsOpen = false
    @State private var window: NSWindow?
    /// Holds the main column still while the window frame animates, so the controls do not slide.
    @State private var frozenMainWidth: CGFloat?
    /// The sidebar whose opening or closing is animating the window frame.
    @State private var animating: Sidebar?
    /// The mode the user picked over the light's own. `nil` follows the light, so the mode shown never lags its state:
    /// a reveal draws the reported mode at once.
    @State private var pickedMode: LightMode?
    @State private var temperatureKnobLateral = 0.0

    var body: some View {
        let presentation = Presentation(store: store, adding: presence.addingLight)
        LightTimeline(target: store.target) { look in
            VStack(spacing: 0) {
                header(presentation, look)
                if let alert = presentation.alert {
                    HStack(spacing: 10) {
                        Text(alert).foregroundStyle(Theme.alert)
                        TextLink(title: "Try again") { store.target?.retryUnreachable() }
                    }
                    .font(.system(size: 13))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 28)
                    .padding(.top, 8)
                }
                if let hint = presentation.pairingHint, case .controls = presentation.stage {
                    Text(hint)
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.alert)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 28)
                        .padding(.top, 8)
                }
                GeometryReader { proxy in
                    let mainWidth = frozenMainWidth ?? max(0, proxy.size.width - openWidth)
                    HStack(alignment: .top, spacing: 0) {
                        if isShown(.lights) {
                            LightsSidebar()
                                .frame(width: Sidebar.lights.width)
                                .frame(maxHeight: .infinity, alignment: .top)
                                .overlay(alignment: .trailing) { Theme.hairline.frame(width: 1) }
                        }
                        mainColumn(presentation, look)
                            .frame(width: mainWidth)
                            .frame(maxHeight: .infinity)
                        if isShown(.scenes) {
                            sidebar(presentation)
                                .frame(width: Sidebar.scenes.width)
                                .frame(maxHeight: .infinity, alignment: .top)
                                .overlay(alignment: .leading) { Theme.hairline.frame(width: 1) }
                        }
                    }
                    // The window grows on the animating sidebar's edge, so the row holds on to the other one.
                    .frame(width: proxy.size.width, alignment: animating == .lights ? .trailing : .leading)
                }
                // Clip sideways only: a sidebar slides past the window edge, while the orb's bloom must be free to
                // spill above the columns. A plain `.clipped()` cut it into a hard line in short windows.
                .mask(Rectangle().padding(.vertical, -400))
                .padding(.top, 12)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .glow(look, presentation.readout, spread: .window)
            .background(Theme.base.ignoresSafeArea())
        }
        // A sidebar's width joins the minimum only once it has finished opening, so the animation is never clamped.
        .frame(
            minWidth: Theme.mainMinWidth + width(of: Sidebar.allCases.filter { isOpen($0) && animating != $0 }),
            idealWidth: 680, minHeight: 600, idealHeight: 620
        )
        .foregroundStyle(Theme.text)
        .fontDesign(.rounded)
        .preferredColorScheme(.dark)
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button {
                    toggle(.lights)
                } label: {
                    Image(systemName: "sidebar.left")
                }
                .help(lightsOpen ? "Hide lights" : "Show lights")
                .accessibilityLabel("Lights")
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    toggle(.scenes)
                } label: {
                    Image(systemName: "sidebar.right")
                }
                .help(scenesOpen ? "Hide scenes and effects" : "Show scenes and effects")
                .accessibilityLabel("Scenes and effects")
            }
        }
        .toolbarBackground(.hidden, for: .windowToolbar)
        .background(WindowBridge(configure: configure, onVisibilityChange: { presence.windowVisible = $0 }))
        .environment(\.isOnScreen, presence.windowVisible)
        .onAppear { pickedMode = nil }
        .onAppear {
            // Until the user has opened or closed it, the lights sidebar shows once there is a second light to reach.
            if Launch.defaults.object(forKey: "lightsSidebarOpen") == nil,
                Sidebar.lightsOpenUnasked(lights: store.lights.count)
            {
                lightsOpen = true
            }
        }
        .onChange(of: store.target?.displayed.map { LightMode($0.color) }) { pickedMode = nil }
    }

    // MARK: Header

    private func header(_ presentation: Presentation, _ look: LightLook) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(presentation.name)
                .font(.system(size: 20, weight: .semibold))
                .tracking(-0.2)
                .lineLimit(1)
            Spacer(minLength: 12)
            StatusLabel(text: presentation.status, tone: presentation.tone, look: look)
        }
        .padding(.horizontal, 28)
        .padding(.top, 4)
    }

    // MARK: Main column

    @ViewBuilder
    private func mainColumn(_ presentation: Presentation, _ look: LightLook) -> some View {
        Group {
            switch presentation.stage {
            case let .controls(state):
                controls(state, look, name: presentation.name, readout: presentation.readout)
                    .readout(presentation.readout)
            case .choose:
                BulbChooser(compact: false)
            case .add:
                BulbChooser(compact: false, adding: true)
            case let .message(message):
                StageMessageView(message: message, presentation: presentation, compact: false)
            }
        }
        .frame(maxWidth: 340)
        .padding(.horizontal, 28)
        .padding(.bottom, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func controls(_ state: LightState, _ look: LightLook, name: String, readout: Readout) -> some View {
        let mode = pickedMode ?? LightMode(state.color)
        return VStack(spacing: 0) {
            if store.lights.count > 1, let target = store.target {
                // One target at a time. The lights sidebar is where the others are.
                ZStack {
                    StageOrb(target: target)
                        .id(target.id)
                        .transition(.modeSwap(reduceMotion: reduceMotion))
                }
                .animation(Motion.modeSwitch(reduceMotion: reduceMotion), value: target.id)
            } else {
                Orb(look: look, size: StageOrb.size, name: name) { store.target?.togglePower() }
            }
            VStack(spacing: 0) {
                let summary = store.target.map { Describe.target($0, state) } ?? Describe.light(state)
                ReadoutText(text: summary, alignment: .center)
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.secondary)
                    .padding(.top, 22)
                    .contentTransition(.opacity)
                ModePicker(selection: Binding(get: { mode }, set: { pickedMode = $0 }), compact: false)
                    .frame(maxWidth: 220)
                    .padding(.top, 20)
                ZStack {
                    switch mode {
                    case .color:
                        ColorWheel(point: state.color.hueSaturation, showsKnob: state.effect == nil) {
                            store.target?.adjustColor(.color($0))
                        }
                        .frame(width: 208, height: 208)
                        .transition(.modeSwap(reduceMotion: reduceMotion))
                    case .white:
                        TemperatureDisc(state: state, lateral: $temperatureKnobLateral) {
                            store.target?.adjustColor($0)
                        }
                        .frame(width: 208, height: 208)
                        .transition(.modeSwap(reduceMotion: reduceMotion))
                    }
                }
                .frame(height: 208)
                .animation(Motion.modeSwitch(reduceMotion: reduceMotion), value: mode)
                .padding(.top, 18)
                HStack(spacing: 12) {
                    Image(systemName: "sun.max")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Theme.secondary)
                        .accessibilityHidden(true)
                    BrightnessPill(brightness: state.brightness, look: look, height: 44) {
                        store.target?.adjustBrightness($0)
                    }
                    ReadoutText(text: Describe.percent(state.brightness))
                        .contentTransition(.numericText(value: Double(state.brightness.raw)))
                        .font(.system(size: 15, weight: .medium))
                        .monospacedDigit()
                        .frame(minWidth: 40, alignment: .trailing)
                }
                .padding(.top, 24)
            }
            .opacity(readout != .known || look.isOn ? 1 : 0.5)
            .animation(Reveal.orb.animation(to: readout, reduceMotion: reduceMotion), value: readout)
        }
    }

    // MARK: Sidebar

    @ViewBuilder
    private func sidebar(_ presentation: Presentation) -> some View {
        let state = presentation.controlled
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                SectionTitle("Scenes").padding(.bottom, 6)
                if presentation.hasControls {
                    SceneList(scenes: scenes, compact: false, isShown: { store.target?.shows($0) ?? false }) {
                        let scene = $0
                        withAnimation(Motion.glide(reduceMotion: reduceMotion)) { store.target?.apply(scene) }
                    }
                    .readout(presentation.readout)
                    SectionTitle("Effects").padding(.top, 24).padding(.bottom, 6)
                    EffectsSection(
                        state: state, compact: false, toggle: { store.target?.toggleEffect($0) },
                        setSpeed: { store.target?.startEffect($0.effect, speed: $1) }
                    )
                    .readout(presentation.readout)
                } else {
                    Text("Scenes and effects appear once a light is connected.")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.top, 6)
            .padding(.horizontal, 18)
            .padding(.bottom, 30)
            .opacity(state?.isOn == false ? 0.5 : 1)
            .animation(
                Reveal.orb.animation(to: presentation.readout, reduceMotion: reduceMotion), value: presentation.readout)
        }
        .scrollIndicators(.never)
    }

    // MARK: Window

    private func configure(_ window: NSWindow) {
        self.window = window
        window.titlebarAppearsTransparent = true
        window.styleMask.insert(.fullSizeContentView)
        window.backgroundColor = NSColor(Theme.base)
        window.appearance = NSAppearance(named: .darkAqua)
    }

    // MARK: Sidebars

    private func isOpen(_ sidebar: Sidebar) -> Bool {
        switch sidebar {
        case .lights: lightsOpen
        case .scenes: scenesOpen
        }
    }

    /// A closing sidebar stays in the row until the window has finished shrinking over it.
    private func isShown(_ sidebar: Sidebar) -> Bool { isOpen(sidebar) || animating == sidebar }

    private func width(of sidebars: [Sidebar]) -> CGFloat { sidebars.reduce(0) { $0 + $1.width } }

    private var openWidth: CGFloat { width(of: Sidebar.allCases.filter(isOpen)) }

    /// Grows or shrinks the window by the sidebar's width on that sidebar's edge, so the controls keep their width
    /// and their place.
    private func toggle(_ sidebar: Sidebar) {
        guard let window, animating == nil else { return }
        let opening = !isOpen(sidebar)
        frozenMainWidth = window.contentLayoutRect.width - openWidth
        animating = sidebar
        switch sidebar {
        case .lights: lightsOpen = opening
        case .scenes: scenesOpen = opening
        }

        let frame = sidebar.frame(from: window.frame, opening: opening, within: window.screen?.visibleFrame)
        let finish: @MainActor () -> Void = {
            frozenMainWidth = nil
            animating = nil
        }
        guard !reduceMotion else {
            window.setFrame(frame, display: true)
            finish()
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.38
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.3, 0.7, 0.2, 1)
            window.animator().setFrame(frame, display: true)
        } completionHandler: {
            MainActor.assumeIsolated { finish() }
        }
    }
}
