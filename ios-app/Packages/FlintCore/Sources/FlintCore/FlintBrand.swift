import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// User-selected app appearance. Defaults to Dark to preserve Flint's dark-amber identity,
/// while supporting Light and System across every root and sheet.
public enum FlintAppearancePreference: String, CaseIterable, Identifiable, Sendable {
    public static let storageKey = "flint.appearance"

    case dark
    case light
    case system

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .dark: "Dark"
        case .light: "Light"
        case .system: "System"
        }
    }

    public var detail: String {
        switch self {
        case .dark: "Warm dark amber palette"
        case .light: "Warm paper light palette"
        case .system: "Matches iPhone appearance"
        }
    }

    public var colorScheme: ColorScheme? {
        switch self {
        case .dark: .dark
        case .light: .light
        case .system: nil
        }
    }

    public static func current(defaults: UserDefaults = .standard) -> Self {
        guard let raw = defaults.string(forKey: storageKey),
              let preference = Self(rawValue: raw) else { return .dark }
        return preference
    }
}

/// Flint's adaptive "Modern Ember" palette with WCAG-verified opaque sRGB light/dark pairs.
/// Provides both SwiftUI `Color` (host app, widgets, reports) and `UIColor` (UIKit chrome, shield).
public enum FlintBrand {
    // MARK: Dark hex tokens
    public static let nightHex: UInt32 = 0x0C0E13
    public static let groundHex: UInt32 = 0x100E10
    public static let sheetHex: UInt32 = 0x242024
    public static let cardHex: UInt32 = 0x1C191C
    public static let barHex: UInt32 = 0x191719
    public static let ridgeHex: UInt32 = 0x2C2522
    public static let duskHex: UInt32 = 0x4B3322
    public static let boneHex: UInt32 = 0xF8F0E2
    public static let mistHex: UInt32 = 0xD1C6B6
    public static let stoneHex: UInt32 = 0xACA193
    public static let emberHex: UInt32 = 0xF5A52B
    public static let emberTextHex: UInt32 = 0xFFC675
    public static let glowHex: UInt32 = 0xFFE7C2
    public static let flameHex: UInt32 = 0xF7BE6A
    public static let sparkHighlightHex: UInt32 = 0xFAC775
    public static let emberTopHex: UInt32 = 0xF8B84E
    public static let onEmberHex: UInt32 = 0x301B04
    public static let onBoneHex: UInt32 = 0x141316
    public static let knobHex: UInt32 = 0xFFF6E8
    public static let faintHex: UInt32 = 0x9A9083
    public static let softBoneHex: UInt32 = 0xE4DACB
    public static let segmentHex: UInt32 = 0x2A262A
    public static let dangerHex: UInt32 = 0xFF928A
    public static let borderHex: UInt32 = 0x403A38
    public static let controlBorderHex: UInt32 = 0x938575

    // MARK: Light hex tokens
    public static let nightLightHex: UInt32 = 0xF1E9DC
    public static let groundLightHex: UInt32 = 0xFAF6EF
    public static let sheetLightHex: UInt32 = 0xFFFCF7
    public static let cardLightHex: UInt32 = 0xFFFFFF
    public static let barLightHex: UInt32 = 0xF5EFE6
    public static let ridgeLightHex: UInt32 = 0xDED3C5
    public static let duskLightHex: UInt32 = 0xEAD7BF
    public static let boneLightHex: UInt32 = 0x241C15
    public static let mistLightHex: UInt32 = 0x574D43
    public static let stoneLightHex: UInt32 = 0x716458
    public static let emberTextLightHex: UInt32 = 0x884400
    public static let onBoneLightHex: UInt32 = 0xFAF6EF
    public static let faintLightHex: UInt32 = 0x716458
    public static let softBoneLightHex: UInt32 = 0x3D342B
    public static let segmentLightHex: UInt32 = 0xEAE1D4
    public static let dangerLightHex: UInt32 = 0xB1252C
    public static let borderLightHex: UInt32 = 0xDDD4C8
    public static let controlBorderLightHex: UInt32 = 0x88796B

    // MARK: Adaptive SwiftUI colors
    public static var night: Color { adaptive(light: nightLightHex, dark: nightHex) }
    public static var ground: Color { adaptive(light: groundLightHex, dark: groundHex) }
    public static var sheet: Color { adaptive(light: sheetLightHex, dark: sheetHex) }
    public static var card: Color { adaptive(light: cardLightHex, dark: cardHex) }
    public static var bar: Color { adaptive(light: barLightHex, dark: barHex) }
    public static var ridge: Color { adaptive(light: ridgeLightHex, dark: ridgeHex) }
    public static var dusk: Color { adaptive(light: duskLightHex, dark: duskHex) }
    public static var bone: Color { adaptive(light: boneLightHex, dark: boneHex) }
    public static var mist: Color { adaptive(light: mistLightHex, dark: mistHex) }
    public static var stone: Color { adaptive(light: stoneLightHex, dark: stoneHex) }
    public static var ember: Color { color(emberHex) }
    public static var emberText: Color { adaptive(light: emberTextLightHex, dark: emberTextHex) }
    public static var glow: Color { color(glowHex) }
    public static var flame: Color { adaptive(light: emberTextLightHex, dark: flameHex) }
    public static var sparkHighlight: Color { color(sparkHighlightHex) }
    public static var emberTop: Color { color(emberTopHex) }
    public static var onEmber: Color { color(onEmberHex) }
    public static var onBone: Color { adaptive(light: onBoneLightHex, dark: onBoneHex) }
    public static var knob: Color { color(knobHex) }
    public static var faint: Color { adaptive(light: faintLightHex, dark: faintHex) }
    public static var softBone: Color { adaptive(light: softBoneLightHex, dark: softBoneHex) }
    public static var segment: Color { adaptive(light: segmentLightHex, dark: segmentHex) }
    public static var danger: Color { adaptive(light: dangerLightHex, dark: dangerHex) }
    public static var border: Color { adaptive(light: borderLightHex, dark: borderHex) }
    public static var controlBorder: Color { adaptive(light: controlBorderLightHex, dark: controlBorderHex) }

    /// Adaptive primary ink at a token alpha — hairlines, quiet fills, and pills.
    public static func bone(_ opacity: Double) -> Color { bone.opacity(opacity) }

    // Pre-redesign names, kept so older call sites compile.
    public static var spark: Color { ember }
    public static var bronze: Color { ember }
    public static var flint: Color { ground }
    public static var graphite: Color { stone }
    public static var onAccent: Color { onEmber }

    private static func adaptive(light: UInt32, dark: UInt32) -> Color {
        #if canImport(UIKit)
        Color(uiColor: adaptiveUI(light: light, dark: dark))
        #else
        color(dark)
        #endif
    }

    private static func color(_ hex: UInt32) -> Color {
        Color(
            red: Double((hex >> 16) & 0xFF) / 255.0,
            green: Double((hex >> 8) & 0xFF) / 255.0,
            blue: Double(hex & 0xFF) / 255.0
        )
    }

    #if canImport(UIKit)
    public static var nightUI: UIColor { adaptiveUI(light: nightLightHex, dark: nightHex) }
    public static var groundUI: UIColor { adaptiveUI(light: groundLightHex, dark: groundHex) }
    public static var boneUI: UIColor { adaptiveUI(light: boneLightHex, dark: boneHex) }
    public static var mistUI: UIColor { adaptiveUI(light: mistLightHex, dark: mistHex) }
    public static var emberUI: UIColor { uiColor(emberHex) }
    public static var emberTextUI: UIColor { adaptiveUI(light: emberTextLightHex, dark: emberTextHex) }
    public static var onEmberUI: UIColor { uiColor(onEmberHex) }
    public static var borderUI: UIColor { adaptiveUI(light: borderLightHex, dark: borderHex) }
    public static var controlBorderUI: UIColor { adaptiveUI(light: controlBorderLightHex, dark: controlBorderHex) }
    public static var segmentUI: UIColor { adaptiveUI(light: segmentLightHex, dark: segmentHex) }

    private static func adaptiveUI(light: UInt32, dark: UInt32) -> UIColor {
        UIColor { traits in
            traits.userInterfaceStyle == .dark ? uiColor(dark) : uiColor(light)
        }
    }

    private static func uiColor(_ hex: UInt32) -> UIColor {
        UIColor(
            red: CGFloat((hex >> 16) & 0xFF) / 255.0,
            green: CGFloat((hex >> 8) & 0xFF) / 255.0,
            blue: CGFloat(hex & 0xFF) / 255.0,
            alpha: 1.0
        )
    }
    #endif
}
