import SwiftUI
import AppKit

extension Color {
    /// Dynamic colour that follows the effective appearance of the view it is drawn in.
    init(light: Color, dark: Color) {
        self.init(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(dark) : NSColor(light)
        })
    }
    init(hex: UInt32, alpha: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255, opacity: alpha)
    }
}

/// Colour tokens taken from the design mockup (DESIGN_OUTPUT.html).
enum Theme {
    static let win = Color(light: Color(hex: 0xE9EBF0), dark: Color(hex: 0x121215))
    static let card = Color(light: .white, dark: Color(hex: 0x1F1F23))
    static let fill = Color(light: Color(hex: 0x767680, alpha: 0.12), dark: Color(hex: 0x787880, alpha: 0.24))
    static let inset = Color(light: Color(hex: 0x767680, alpha: 0.07), dark: Color(white: 1, opacity: 0.045))
    static let fg = Color(light: Color(hex: 0x1D1D1F), dark: Color(hex: 0xF5F5F7))
    static let fg2 = Color(light: Color(hex: 0x636366), dark: Color(hex: 0xA1A1A6))
    static let line = Color(light: Color(white: 0, opacity: 0.08), dark: Color(white: 1, opacity: 0.08))
    static let acc = Color(light: Color(hex: 0x0068D6), dark: Color(hex: 0x409CFF))
    static let sel = Color(light: Color(hex: 0x0068D6), dark: Color(hex: 0x0A5CCB))
    static let track = Color(light: Color(hex: 0x767680, alpha: 0.18), dark: Color(hex: 0x787880, alpha: 0.32))
    static let ok = Color(light: Color(hex: 0x1B7030), dark: Color(hex: 0x5AD072))
    static let okBg = Color(light: Color(hex: 0x34C759, alpha: 0.16), dark: Color(hex: 0x34C759, alpha: 0.2))
    static let warn = Color(light: Color(hex: 0x9A4C00), dark: Color(hex: 0xFFAA33))
    static let warnBg = Color(light: Color(hex: 0xFF9500, alpha: 0.15), dark: Color(hex: 0xFF9500, alpha: 0.18))
    static let err = Color(light: Color(hex: 0xB3241A), dark: Color(hex: 0xFF6B60))
    static let errBg = Color(light: Color(hex: 0xFF3B30, alpha: 0.13), dark: Color(hex: 0xFF3B30, alpha: 0.2))
    static let info = Color(light: Color(hex: 0x0058B8), dark: Color(hex: 0x6CB4FF))
    static let infoBg = Color(light: Color(hex: 0x007AFF, alpha: 0.14), dark: Color(hex: 0x0A84FF, alpha: 0.24))
    static let intv = Color(light: Color(hex: 0x7E32B0), dark: Color(hex: 0xC88BFF))
    static let intvBg = Color(light: Color(hex: 0xAF52DE, alpha: 0.15), dark: Color(hex: 0xAF52DE, alpha: 0.24))
    static let mute = Color(light: Color(hex: 0x5F5F64), dark: Color(hex: 0xAEAEB2))
    static let muteBg = Color(light: Color(hex: 0x8E8E93, alpha: 0.18), dark: Color(hex: 0x8E8E93, alpha: 0.22))
    static let warnCardBg = Color(light: Color(hex: 0xFFEBD6), dark: Color(hex: 0x3A2A12))

    static let cardRadius: CGFloat = 20
    static let tileRadius: CGFloat = 14
    static let pad: CGFloat = 20

    /// Avatar tint pairs (background, foreground).
    static let avatars: [(Color, Color)] = [
        (Color(light: Color(hex: 0xDCE8FA), dark: Color(hex: 0x1C3557)), Color(light: Color(hex: 0x0B4FA8), dark: Color(hex: 0xA9CCFF))),
        (Color(light: Color(hex: 0xDDF2E2), dark: Color(hex: 0x1C3D26)), Color(light: Color(hex: 0x1E6B32), dark: Color(hex: 0x9BE3AE))),
        (Color(light: Color(hex: 0xFCE8D2), dark: Color(hex: 0x4A2F12)), Color(light: Color(hex: 0x94480A), dark: Color(hex: 0xFFC98A))),
        (Color(light: Color(hex: 0xEDE1F7), dark: Color(hex: 0x3A2550)), Color(light: Color(hex: 0x6E2BA0), dark: Color(hex: 0xDCB8FF))),
        (Color(light: Color(hex: 0xD6EFF0), dark: Color(hex: 0x123C3E)), Color(light: Color(hex: 0x0F6466), dark: Color(hex: 0x93E0E2))),
        (Color(light: Color(hex: 0xF9DDE6), dark: Color(hex: 0x4A1D2E)), Color(light: Color(hex: 0xA12052), dark: Color(hex: 0xFFB0CB))),
    ]
}

extension StatusKind {
    var fg: Color {
        switch self {
        case .needsYou: Theme.warn; case .submitted: Theme.ok; case .ready: Theme.info; case .error: Theme.err
        case .interview, .assessment, .offer: Theme.intv; case .skipped, .rejected, .withdrawn: Theme.mute
        }
    }
    var bg: Color {
        switch self {
        case .needsYou: Theme.warnBg; case .submitted: Theme.okBg; case .ready: Theme.infoBg; case .error: Theme.errBg
        case .interview, .assessment, .offer: Theme.intvBg; case .skipped, .rejected, .withdrawn: Theme.muteBg
        }
    }
}

enum ReplyStyle {
    static func colors(_ category: String) -> (Color, Color) {
        switch category {
        case "interview", "assessment": (Theme.intv, Theme.intvBg)
        case "received": (Theme.ok, Theme.okBg)
        case "rejection": (Theme.mute, Theme.muteBg)
        default: (Theme.info, Theme.infoBg)
        }
    }
}

/// Deterministic avatar tint for a company name.
func avatarTint(_ name: String) -> (Color, Color) {
    let h = name.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
    return Theme.avatars[h % Theme.avatars.count]
}
