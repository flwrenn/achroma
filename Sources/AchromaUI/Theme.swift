import BulbKit
import SwiftUI

/// Design tokens from the approved mockup. The only accent is the live light color.
enum Theme {
    static let base = Color(hex: 0x17130F)
    static let text = Color(hex: 0xF3EDE4)
    static let secondary = text.opacity(0.66)
    static let hairline = text.opacity(0.10)
    static let rowDivider = text.opacity(0.07)
    static let track = text.opacity(0.08)
    static let hover = text.opacity(0.05)
    static let segment = text.opacity(0.07)
    static let segmentSelected = text.opacity(0.13)
    static let problem = Color(hex: 0xE8826E)
    static let alert = Color(hex: 0xF2AB9B)
    static let offOrbLight = Color(hex: 0x3D352D)
    static let offOrbDark = Color(hex: 0x231E19)

    static let sidebarWidth: CGFloat = 260
    static let lightsSidebarWidth: CGFloat = 190
    static let mainMinWidth: CGFloat = 400
    static let easeDuration = 0.38
    static let ease = Animation.timingCurve(0.3, 0.7, 0.2, 1, duration: easeDuration)
}

extension Color {
    init(hex: UInt32) {
        self.init(
            red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }

    init(_ rgb: RGB) {
        self.init(red: rgb.r, green: rgb.g, blue: rgb.b)
    }
}
