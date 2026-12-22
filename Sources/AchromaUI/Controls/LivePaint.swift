import BulbKit
import SwiftUI

/// A rectangle of a light's live color, for `cut` or a gradient mask to shape into the part it colors.
///
/// An effect plays as a Core Animation loop here, so nothing in the app runs per frame. Sampled on a `Clock`, Candle took
/// about 40% of a core in the window: SwiftUI walks and lays out the whole window for a change of one color.
struct LivePaint: View {
    enum Coat {
        /// Several lights blended into one color.
        case mean
        /// Several lights side by side.
        case each
    }

    let look: LightLook
    var coat = Coat.mean
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let running = look.loop {
            // An overlay, because an `NSView` brings a text baseline that would move whatever is aligned to it.
            Color.clear.overlay { EffectTint(running: running) }
        } else {
            // A mix of effects has no one loop to play, so it is sampled.
            Clock(interval: 1.0 / 30, running: look.moves) { now in
                let date = reduceMotion ? nil : now
                switch coat {
                case .mean: Color(look.rgb(at: date))
                case .each:
                    let colors = look.fill(at: date).map { Color($0) }
                    if colors.count == 1 {
                        colors[0]
                    } else {
                        LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing)
                    }
                }
            }
        }
    }
}

/// A small round light in the live color.
struct LiveDot: View {
    let look: LightLook
    let glow: Double
    let radius: CGFloat

    var body: some View {
        LivePaint(look: look).cut { Circle() }.liveShadow(look, opacity: glow, radius: radius) { Circle() }
    }
}

extension View {
    /// Cuts live paint to a shape, drawn once into a bitmap. Core Animation draws a vector clip such as `clipShape` again
    /// on every frame of an effect: around the brightness pill it cost the window server 50 ms of GPU time a second.
    func cut(alignment: Alignment = .center, @ViewBuilder to shape: () -> some View) -> some View {
        mask(alignment: alignment) { shape().drawingGroup() }
    }

    /// `shadow(color:radius:)` in the live color. A shadow takes a color, which an effect would have to change on every
    /// frame, so this blurs `silhouette` into a mask over the paint.
    func liveShadow(
        _ look: LightLook, opacity: Double, radius: CGFloat, @ViewBuilder of silhouette: () -> some View
    ) -> some View {
        let reach = 3 * radius
        return background {
            LivePaint(look: look)
                .cut { silhouette().padding(reach).blur(radius: radius) }
                .padding(-reach)
                .opacity(opacity)
                .allowsHitTesting(false)
        }
    }
}
