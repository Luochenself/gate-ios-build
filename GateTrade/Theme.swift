import SwiftUI
import UIKit

enum AppTheme {
    private static func dynamic(light: UInt, dark: UInt) -> Color {
        Color(UIColor { trait in
            let hex = trait.userInterfaceStyle == .dark ? dark : light
            return UIColor(
                red: CGFloat((hex >> 16) & 0xFF) / 255,
                green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255,
                alpha: 1
            )
        })
    }
    static let bgTop = dynamic(light: 0xF3F6FB, dark: 0x0F161E)
    static let bgBottom = dynamic(light: 0xE8EEF7, dark: 0x1A222A)
    static let card = dynamic(light: 0xFFFFFF, dark: 0x2A3038)
    static let textPrimary = dynamic(light: 0x0F171A, dark: 0xE9EDF2)
    static let textSecondary = dynamic(light: 0x5B6575, dark: 0x9CA5B3)
    static let fieldBorder = dynamic(light: 0xCBD5E0, dark: 0x4D5561)
    static let fieldBg = dynamic(light: 0xFFFFFF, dark: 0x21262E)
    static let resultBg = dynamic(light: 0x0F171A, dark: 0x000000)
    static let resultText = dynamic(light: 0xE2E7ED, dark: 0xC4CAD1)
    static let longTint = Color(hex: 0xFF2C55)
    static let shortTint = Color(hex: 0x00BB7B)
    static let closeTint = Color(hex: 0x2563EB)
    static let accentTint = Color(hex: 0x2563EB)
    static let dangerTint = Color(hex: 0xDC2626)
    static let successTint = Color(hex: 0x16A34A)
}

extension Color {
    init(hex: UInt, alpha: Double = 1.0) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: alpha
        )
    }
}

/// 原生面板共享边框和层次，图表保持自己的主题。
struct TradePanel: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        shape.fill(AppTheme.card)
            .overlay(shape.strokeBorder(AppTheme.fieldBorder.opacity(scheme == .dark ? 0.65 : 0.45), lineWidth: 0.75))
            .shadow(color: Color(hex: 0x17365A, alpha: scheme == .dark ? 0 : 0.045), radius: 9, y: 3)
    }
}
