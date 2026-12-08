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

    func makeNSView(context: Context) -> DotView { DotView() }

    func updateNSView(_ view: DotView, context: Context) {
        view.show(effect, speed: speed, moving: !context.environment.accessibilityReduceMotion)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: DotView, context: Context) -> CGSize? {
        CGSize(width: DotView.size, height: DotView.size)
    }
}

final class DotView: NSView {
    static let size: CGFloat = 10

    private let dot = CALayer()
    private var shown: Shown?
    /// Kept so a change of speed only retimes the animation. Building all 12 loops takes 2 to 5 ms in a debug build, too
    /// much for every step of a dragged speed slider.
    private var loop: (effect: Effect, preview: PreviewLoop, colors: [CGColor])?

    private struct Shown: Equatable {
        let effect: Effect
        let speed: UInt8
        let moving: Bool
    }

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: Self.size, height: Self.size))
        wantsLayer = true
        layer?.masksToBounds = false
        // The glow of `Swatch`.
        dot.frame = bounds
        dot.cornerRadius = Self.size / 2
        dot.shadowRadius = 5
        dot.shadowOpacity = 0.7
        dot.shadowOffset = .zero
        layer?.addSublayer(dot)
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(restartFromClock), name: NSWorkspace.didWakeNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(restartFromClock), name: .NSSystemClockDidChange, object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used from a nib") }

    /// The dot sits inside the effect row's button and must let the row take its clicks.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Core Animation's clock stops while the Mac sleeps, and setting the time moves only the effect clock. Either
    /// leaves every loop off the orb by the jump: for Prism, 162/255 after 23 minutes, found by moving the wall clock in
    /// a test rather than by sleeping the Mac.
    @objc private func restartFromClock() {
        guard let shown else { return }
        self.shown = nil
        show(shown.effect, speed: shown.speed, moving: shown.moving)
    }

    /// Rebuilds the animation only when what it shows changes, not on every SwiftUI update.
    func show(_ effect: Effect, speed: UInt8, moving: Bool) {
        let next = Shown(effect: effect, speed: speed, moving: moving)
        guard next != shown else { return }
        shown = next

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        // The still frame stays under the animation, for Reduce Motion and for `--snapshot`, which draws the layers
        // without running their animations.
        let still = cgColor(effect.preview(at: Effect.stillTime))
        dot.backgroundColor = still
        dot.shadowColor = still
        dot.removeAllAnimations()
        guard moving else { return }

        if loop?.effect != effect {
            let preview = effect.previewLoop
            // The first color again at the end, so the last step of a pass is one sample long like every other.
            loop = (effect, preview, (preview.colors + preview.colors.prefix(1)).map(cgColor))
        }
        guard let (_, preview, colors) = loop else { return }
        let rate = EffectClock.rate(speed: speed)
        // Core Animation would start the loop when the transaction commits, which can come well after this reads the
        // clock: a commit 250 ms late left a Prism dot 37/255 behind the orb. Both are pinned to one moment instead.
        let now = (date: Date.now, media: dot.convertTime(CACurrentMediaTime(), from: nil))
        let start = preview.offset(at: EffectClock.time(now.date, speed: speed)) / rate
        for keyPath in ["backgroundColor", "shadowColor"] {
            let animation = CAKeyframeAnimation(keyPath: keyPath)
            animation.values = colors
            animation.calculationMode = .linear
            animation.duration = preview.duration(speed: speed)
            animation.beginTime = now.media
            animation.timeOffset = start
            animation.repeatCount = .infinity
            // Otherwise leaving the layer tree, as a dot scrolled out of the sidebar's lazy grid does, ends the loop
            // for good: the dot comes back on its still frame.
            animation.isRemovedOnCompletion = false
            dot.add(animation, forKey: keyPath)
        }
    }
}

/// In the color space `Color(_: RGB)` uses, so the dot matches `Swatch`.
private func cgColor(_ rgb: RGB) -> CGColor {
    CGColor(srgbRed: rgb.r, green: rgb.g, blue: rgb.b, alpha: 1)
}
