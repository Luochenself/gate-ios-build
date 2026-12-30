import SwiftUI

enum AppTheme {
    static let bgTop = Color("BgTop")
    static let bgBottom = Color("BgBottom")
    static let card = Color("Card")
    static let textPrimary = Color("TextPrimary")
    static let textSecondary = Color("TextSecondary")
    static let fieldBorder = Color("FieldBorder")
    static let fieldBg = Color("FieldBg")
    static let resultBg = Color("ResultBg")
    static let resultText = Color("ResultText")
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
