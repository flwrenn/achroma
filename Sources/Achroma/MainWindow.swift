import AppKit
import BulbKit
import SwiftUI

struct MainWindow: View {
    let scenes: [LightScene]
    @Environment(LightStore.self) private var store
    @Environment(Presence.self) private var presence
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("sidebarOpen", store: Launch.defaults) private var sidebarOpen = true
    @State private var window: NSWindow?
    /// Holds the main column still while the window frame animates, so the controls do not slide.
    @State private var frozenMainWidth: CGFloat?
    @State private var sidebarAnimating = false
    @State private var mode: LightMode = .white
    @State private var temperatureKnobLateral = 0.0

    var body: some View {
        let presentation = Presentation(store: store)
        LightTimeline(target: store.target) { look in
            VStack(spacing: 0) {
                header(presentation, look)
                if let alert = presentation.alert {
                    HStack(spacing: 10) {
                        Text(alert).foregroundStyle(Theme.alert)
                        TextLink(title: "Try again") { store.target?.retry() }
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
                    let mainWidth = frozenMainWidth ?? max(0, proxy.size.width - (sidebarOpen ? Theme.sidebarWidth : 0))
                    HStack(alignment: .top, spacing: 0) {
                        mainColumn(presentation, look, width: mainWidth)
                            .frame(width: mainWidth)
                            .frame(maxHeight: .infinity)
                        if sidebarOpen || sidebarAnimating {
                            sidebar(presentation)
                                .frame(width: Theme.sidebarWidth)
                                .frame(maxHeight: .infinity, alignment: .top)
                                .overlay(alignment: .leading) { Theme.hairline.frame(width: 1) }
                        }
                    }
                    .frame(width: proxy.size.width, alignment: .leading)
                }
                // Clip sideways only: the sidebar slides past the window edge, while the orb's bloom must be free to
                // spill above the columns. A plain `.clipped()` cut it into a hard line in short windows.
                .mask(Rectangle().padding(.vertical, -400))
                .padding(.top, 12)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .glow(look, spread: .window)
            .background(Theme.base.ignoresSafeArea())
        }
        // The sidebar's width joins the minimum only once it has finished opening, so the animation is never clamped.
        .frame(minWidth: Theme.mainMinWidth + (sidebarOpen && !sidebarAnimating ? Theme.sidebarWidth : 0), idealWidth: 680, minHeight: 600, idealHeight: 620)
        .foregroundStyle(Theme.text)
        .fontDesign(.rounded)
        .preferredColorScheme(.dark)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button(action: toggleSidebar) {
                    Image(systemName: "sidebar.right")
                }
                .help(sidebarOpen ? "Hide scenes and effects" : "Show scenes and effects")
                .accessibilityLabel("Scenes and effects")
            }
        }
        .toolbarBackground(.hidden, for: .windowToolbar)
        .background(WindowBridge(configure: configure, onVisibilityChange: { presence.windowVisible = $0 }))
        .onAppear { if let color = store.target?.displayed?.color { mode = LightMode(color) } }
        .onChange(of: store.target?.displayed.map { LightMode($0.color) }) { _, new in if let new { mode = new } }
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
    private func mainColumn(_ presentation: Presentation, _ look: LightLook, width: CGFloat) -> some View {
        Group {
            switch presentation.stage {
            case let .controls(state):
                controls(state, look, name: presentation.name, columnWidth: width)
            case .choose:
                BulbChooser(compact: false)
            case let .message(message):
                StageMessageView(message: message, presentation: presentation, compact: false)
            }
        }
        .frame(maxWidth: 340)
        .padding(.horizontal, 28)
        .padding(.bottom, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func controls(_ state: LightState, _ look: LightLook, name: String, columnWidth: CGFloat) -> some View {
        VStack(spacing: 0) {
            if store.lights.count > 1 {
                Orbit(columnWidth: columnWidth)
            } else {
                Orb(look: look, size: OrbitLayout.centerSize, name: name) { store.target?.togglePower() }
            }
            VStack(spacing: 0) {
                Text(store.target.map { Describe.target($0, state) } ?? Describe.light(state))
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.secondary)
                    .padding(.top, 22)
                    .contentTransition(.opacity)
                ModePicker(selection: $mode, compact: false)
                    .frame(maxWidth: 220)
                    .padding(.top, 20)
                ZStack {
                    switch mode {
                    case .color:
                        ColorWheel(point: state.color.hueSaturation, showsKnob: state.effect == nil) { store.target?.adjustColor(.color($0)) }
                            .frame(width: 208, height: 208)
                            .transition(.modeSwap(reduceMotion: reduceMotion))
                    case .white:
                        TemperatureDisc(state: state, lateral: $temperatureKnobLateral) { store.target?.adjustColor($0) }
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
                    BrightnessPill(brightness: state.brightness, look: look, height: 44) { store.target?.adjustBrightness($0) }
                    Text(Describe.percent(state.brightness))
                        .font(.system(size: 15, weight: .medium))
                        .monospacedDigit()
                        .frame(minWidth: 40, alignment: .trailing)
                }
                .padding(.top, 24)
            }
            .opacity(look.isOn ? 1 : 0.5)
        }
    }

    // MARK: Sidebar

    @ViewBuilder
    private func sidebar(_ presentation: Presentation) -> some View {
        let state: LightState? = if case let .controls(state) = presentation.stage { state } else { nil }
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                SectionTitle("Scenes").padding(.bottom, 6)
                if let state {
                    SceneList(scenes: scenes, state: state, compact: false) { store.target?.apply($0) }
                    SectionTitle("Effects").padding(.top, 24).padding(.bottom, 6)
                    EffectsSection(state: state, compact: false, toggle: { store.target?.toggleEffect($0) }, setSpeed: { store.target?.startEffect($0.effect, speed: $1) })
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

    /// Grows or shrinks the window by the sidebar's width, so the controls keep their width and stay centered.
    private func toggleSidebar() {
        guard let window, !sidebarAnimating else { return }
        let opening = !sidebarOpen
        let contentWidth = window.contentLayoutRect.width
        frozenMainWidth = contentWidth - (sidebarOpen ? Theme.sidebarWidth : 0)
        sidebarAnimating = true
        sidebarOpen = opening

        var frame = window.frame
        frame.size.width += opening ? Theme.sidebarWidth : -Theme.sidebarWidth
        if let visible = window.screen?.visibleFrame, frame.maxX > visible.maxX {
            frame.origin.x = max(visible.minX, visible.maxX - frame.width)
        }
        let finish: @MainActor () -> Void = {
            frozenMainWidth = nil
            sidebarAnimating = false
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
