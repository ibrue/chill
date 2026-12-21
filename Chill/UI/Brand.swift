import SwiftUI

enum Brand {
    static let name = "Chill"
    static let tagline = "Smart fan control for Apple Silicon"

    static let primary = Color(red: 0.40, green: 0.78, blue: 0.95)
    static let secondary = Color(red: 0.62, green: 0.90, blue: 0.85)
    static let warm = Color(red: 1.00, green: 0.72, blue: 0.30)
    static let hot = Color(red: 0.98, green: 0.42, blue: 0.42)
    static let calm = Color(red: 0.47, green: 0.82, blue: 0.54)

    static let onPrimary = Color(nsColor: rgb(0x06202B))
    static let coolText = adaptive(dark: 0x66C7F2, light: 0x0A7CC2)
    static let warmText = adaptive(dark: 0xFFB84D, light: 0xA86400)
    static let hotText = adaptive(dark: 0xFA6B6B, light: 0xCF3A3A)
    static let calmText = adaptive(dark: 0x78D18A, light: 0x1F8A3B)

    static let cardFill = adaptive(dark: 0xFFFFFF, light: 0xFFFFFF, darkAlpha: 0.06, lightAlpha: 0.55)
    static let meterLabelFill = adaptive(dark: 0x101722, light: 0xFFFFFF, darkAlpha: 0.70, lightAlpha: 0.85)
    static let raisedFill = adaptive(dark: 0xFFFFFF, light: 0xFFFFFF, darkAlpha: 0.11, lightAlpha: 0.80)
    static let hairline = adaptive(dark: 0xFFFFFF, light: 0x0A1E3C, darkAlpha: 0.10, lightAlpha: 0.09)
    static let warmTint = adaptive(dark: 0xFFB84D, light: 0xFFB84D, darkAlpha: 0.13, lightAlpha: 0.22)
    static let hotTint = adaptive(dark: 0xFA6B6B, light: 0xFA6B6B, darkAlpha: 0.16, lightAlpha: 0.18)
    static let selectionFill = adaptive(dark: 0x66C7F2, light: 0x66C7F2, darkAlpha: 0.20, lightAlpha: 0.30)

    static let titleFont = Font.system(size: 17, weight: .semibold, design: .rounded)
    static let cardTitleFont = Font.system(size: 13, weight: .semibold, design: .rounded)
    static let chipFont = Font.system(size: 12, weight: .semibold, design: .rounded)
    static let labelFont = Font.system(size: 11, weight: .medium, design: .rounded)

    private static func rgb(_ hex: UInt32, alpha: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255,
                green: CGFloat((hex >> 8) & 255) / 255,
                blue: CGFloat(hex & 255) / 255, alpha: alpha)
    }

    private static func adaptive(dark: UInt32, light: UInt32,
                                 darkAlpha: CGFloat = 1, lightAlpha: CGFloat = 1) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? rgb(dark, alpha: darkAlpha) : rgb(light, alpha: lightAlpha)
        })
    }

    // Keep the same temperature boundaries for dots, readings and tile fills.
    private static func tier(for temp: Float) -> (color: Color, text: Color, fill: Color) {
        switch temp {
        case ..<50:   return (primary, coolText, cardFill)
        case 50..<70: return (warm, warmText, warmTint)
        default:      return (hot, hotText, hotTint)
        }
    }

    static func tierColor(for temp: Float) -> Color { tier(for: temp).color }
    static func tierTextColor(for temp: Float) -> Color { tier(for: temp).text }
    static func tierFill(for temp: Float) -> Color { tier(for: temp).fill }
}
