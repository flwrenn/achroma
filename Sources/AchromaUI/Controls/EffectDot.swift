import AppKit
import BulbKit
import QuartzCore
import SwiftUI

/// A small dot playing a preview of the effect. Still when motion is reduced.
///
/// The loop runs in Core Animation, so the window server moves it and the app does no work per frame. Ticking it from
/// a `Clock` at 20 Hz re-laid out and redrew the whole window on every tick: 22% to 28% of a core for the 12 dots, and
/// 20% to 24% for one, on `--simulate 3` with the window in front.
struct EffectDot: NSViewRepresentable {
    let effect: Effect
    let speed: UInt8

    func makeNSView(context: Context) -> EffectView { EffectView(.dot) }

    func updateNSView(_ view: EffectView, context: Context) {
        view.show(effect, speed: speed, moving: !context.environment.accessibilityReduceMotion)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: EffectView, context: Context) -> CGSize? {
        CGSize(width: EffectView.dotSize, height: EffectView.dotSize)
    }
}

/// A rectangle of a running effect's color, as big as it is offered. `LivePaint` cuts the orb and its glow out of it.
struct EffectTint: NSViewRepresentable {
    let running: RunningEffect

    func makeNSView(context: Context) -> EffectView { EffectView(.field) }

    func updateNSView(_ view: EffectView, context: Context) {
        view.show(running.effect, speed: running.speed, moving: !context.environment.accessibilityReduceMotion)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: EffectView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }
}

/// Plays an effect's color as a Core Animation loop.
final class EffectView: NSView {
    enum Shape {
        /// A round light with the glow of `Swatch`.
        case dot
        /// The whole view, with no glow.
        case field
    }

    static let dotSize: CGFloat = 10

    private let shape: Shape
    private let dot = CALayer()
    private var shown: Shown?
    /// Kept so a dot that goes still under Reduce Motion and moves again does not sample its loop again. Building all
    /// 12 loops takes 2 to 5 ms in a debug build.
    private var loop: (effect: Effect, preview: PreviewLoop, colors: [CGColor])?

    private struct Shown: Equatable {
        let effect: Effect
        let speed: UInt8
        let moving: Bool
    }

    init(_ shape: Shape) {
        self.shape = shape
        super.init(frame: CGRect(x: 0, y: 0, width: Self.dotSize, height: Self.dotSize))
        wantsLayer = true
        layer?.masksToBounds = false
        dot.frame = bounds
        switch shape {
        case .dot:
            dot.cornerRadius = Self.dotSize / 2
            dot.shadowRadius = 5
            dot.shadowOpacity = 0.7
            dot.shadowOffset = .zero
        case .field:
            dot.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        }
        layer?.addSublayer(dot)
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(restartFromClock(_:)), name: NSWorkspace.didWakeNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(restartFromClock(_:)), name: .NSSystemClockDidChange, object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used from a nib") }

    /// Clicks go to the control around it: the effect row, the orb, the power switch. Such a control needs a `contentShape`
    /// of its own, because the color it shows is not there to be clicked.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Core Animation's clock stops while the Mac sleeps, and setting the time moves only the effect clock. Either
    /// leaves every loop off the orb by the jump: for Prism, 162/255 after 23 minutes, found by moving the wall clock in
    /// a test rather than by sleeping the Mac.
    @objc private func restartFromClock(_ notification: Notification) {
        guard let shown, shown.moving else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        retime(speed: shown.speed)
        CATransaction.commit()
    }

    /// Adds the loop only when the effect or the motion setting changes, not on every SwiftUI update. A change of
    /// speed only retimes the layer the loop plays in.
    func show(_ effect: Effect, speed: UInt8, moving: Bool) {
        let next = Shown(effect: effect, speed: speed, moving: moving)
        guard next != shown else { return }
        let previous = shown
        shown = next

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if previous?.effect != effect || previous?.moving != moving {
            // The still frame stays under the animation, for Reduce Motion and for `--snapshot`, which draws the
            // layers without running their animations.
            let still = cgColor(effect.preview(at: Effect.stillTime))
            dot.backgroundColor = still
            dot.shadowColor = still
            dot.removeAllAnimations()
            guard moving else { return }
            addLoop(effect)
        }
        guard moving else { return }
        retime(speed: speed)
    }

    /// The loop plays in effect seconds. Its begin time is set, so Core Animation does not stamp it at commit, and
    /// is one period in, so the layer time `retime` sets is always past it.
    private func addLoop(_ effect: Effect) {
        if loop?.effect != effect {
            let preview = effect.previewLoop
            // The first color again at the end, so the last step of a pass is one sample long like every other.
            loop = (effect, preview, (preview.colors + preview.colors.prefix(1)).map(cgColor))
        }
        guard let (_, preview, colors) = loop else { return }
        for keyPath in shape == .dot ? ["backgroundColor", "shadowColor"] : ["backgroundColor"] {
            let animation = CAKeyframeAnimation(keyPath: keyPath)
            animation.values = colors
            animation.calculationMode = .linear
            animation.duration = preview.period
            animation.beginTime = preview.period
            animation.repeatCount = .infinity
            // Otherwise leaving the layer tree, as a dot scrolled out of the sidebar's lazy grid does, ends the loop
            // for good: the dot comes back on its still frame.
            animation.isRemovedOnCompletion = false
            dot.add(animation, forKey: keyPath)
        }
    }

    /// Runs the dot's layer at the effect rate, with its time now at the point the effect clock is at, so the loop
    /// agrees with the orb. Changing the speed this way sends Core Animation three numbers; adding the loops again sent
    /// every dot's keyframes, about 25 ms a step of the speed slider in a release build.
    ///
    /// The layer's begin time is pinned to the moment the clock was read. Left alone, Core Animation would start
    /// counting at commit, and a commit 250 ms late left a Prism dot 37/255 behind the orb.
    private func retime(speed: UInt8) {
        guard let preview = loop?.preview else { return }
        let parent = dot.superlayer ?? dot
        let now = (date: Date.now, media: parent.convertTime(CACurrentMediaTime(), from: nil))
        dot.speed = Float(EffectClock.rate(speed: speed))
        dot.beginTime = now.media
        dot.timeOffset = preview.period + preview.offset(at: EffectClock.time(now.date, speed: speed))
    }
}

/// In the color space `Color(_: RGB)` uses, so the dot matches `Swatch`.
private func cgColor(_ rgb: RGB) -> CGColor {
    CGColor(srgbRed: rgb.r, green: rgb.g, blue: rgb.b, alpha: 1)
}
