import Foundation
import SwiftUI

/// Window color-scheme preference.
public enum AetherAppearanceMode: String, CaseIterable, Identifiable, Sendable {
    case system
    case light
    case dark

    public var id: String { rawValue }

    public var titleKey: String {
        switch self {
        case .system: return "Follow System"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }

    public var preferredColorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

/// Precision sRGB color triple (0...255) for deterministic 4-tier spline interpolation and WCAG contrast verification.
public struct AetherRGB: Equatable, Sendable {
    public var r: Double
    public var g: Double
    public var b: Double

    public init(_ r: Double, _ g: Double, _ b: Double) {
        self.r = r
        self.g = g
        self.b = b
    }

    public init(hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")).uppercased()
        let value = UInt64(cleaned, radix: 16) ?? 0
        self.r = Double((value >> 16) & 0xFF)
        self.g = Double((value >> 8) & 0xFF)
        self.b = Double(value & 0xFF)
    }

    public var hexString: String {
        let ri = max(0, min(255, Int(r.rounded())))
        let gi = max(0, min(255, Int(g.rounded())))
        let bi = max(0, min(255, Int(b.rounded())))
        return String(format: "#%02X%02X%02X", ri, gi, bi)
    }

    public func mix(with other: AetherRGB, factor: Double) -> AetherRGB {
        let t = max(0, min(1, factor))
        return AetherRGB(
            r + (other.r - r) * t,
            g + (other.g - g) * t,
            b + (other.b - b) * t
        )
    }

    public var relativeLuminance: Double {
        func channel(_ c: Double) -> Double {
            let s = max(0, min(255, c)) / 255.0
            return s <= 0.03928 ? (s / 12.92) : pow((s + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(r) + 0.7152 * channel(g) + 0.0722 * channel(b)
    }

    public func contrastRatio(with other: AetherRGB) -> Double {
        let l1 = relativeLuminance
        let l2 = other.relativeLuminance
        return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
    }

    /// Binary-search luminance clamp that guarantees white foreground text maintains >= 4.8:1 contrast on primary CTAs.
    public func clampedMaxLuminance(_ maxLum: Double, anchor: AetherRGB) -> AetherRGB {
        if relativeLuminance <= maxLum { return self }
        var lo = 0.0
        var hi = 1.0
        var best = anchor
        for _ in 0..<14 {
            let mid = (lo + hi) * 0.5
            let candidate = mix(with: anchor, factor: mid)
            if candidate.relativeLuminance <= maxLum {
                best = candidate
                hi = mid
            } else {
                lo = mid
            }
        }
        return best
    }

    public func color(opacity: Double = 1.0) -> Color {
        Color(.sRGB, red: max(0, min(255, r)) / 255.0,
              green: max(0, min(255, g)) / 255.0,
              blue: max(0, min(255, b)) / 255.0,
              opacity: opacity)
    }
}

/// 00 Pure Monochrome + 10 Quiet Luxury "Color Study · Light in a Line" 4-tier dynamic themes.
public enum AetherColorStudy: String, CaseIterable, Identifiable, Sendable {
    case pureMonochrome
    case cashmereSand
    case velvetBordeaux
    case nordicFjord
    case smokedIris
    case amberDusk
    case champagneSlate
    case venetianClay
    case silverNoir
    case obsidianPine
    case kyotoMatcha

    public var id: String { rawValue }

    public static var livingStudies: [AetherColorStudy] {
        allCases.filter { !$0.isClassic }
    }

    public var isClassic: Bool {
        self == .pureMonochrome
    }

    public var numberBadge: String {
        switch self {
        case .pureMonochrome: return "00"
        case .cashmereSand: return "01"
        case .velvetBordeaux: return "02"
        case .nordicFjord: return "03"
        case .smokedIris: return "04"
        case .amberDusk: return "05"
        case .champagneSlate: return "06"
        case .venetianClay: return "07"
        case .silverNoir: return "08"
        case .obsidianPine: return "09"
        case .kyotoMatcha: return "10"
        }
    }

    public var englishPrimary: String {
        switch self {
        case .pureMonochrome: return "Pure"
        case .cashmereSand: return "Cashmere"
        case .velvetBordeaux: return "Velvet"
        case .nordicFjord: return "Nordic"
        case .smokedIris: return "Smoked"
        case .amberDusk: return "Amber"
        case .champagneSlate: return "Champagne"
        case .venetianClay: return "Venetian"
        case .silverNoir: return "Silver"
        case .obsidianPine: return "Obsidian"
        case .kyotoMatcha: return "Kyoto"
        }
    }

    public var englishAccent: String {
        switch self {
        case .pureMonochrome: return "Monochrome"
        case .cashmereSand: return "Sand"
        case .velvetBordeaux: return "Bordeaux"
        case .nordicFjord: return "Fjord"
        case .smokedIris: return "Iris"
        case .amberDusk: return "Dusk"
        case .champagneSlate: return "Slate"
        case .venetianClay: return "Clay"
        case .silverNoir: return "Noir"
        case .obsidianPine: return "Pine"
        case .kyotoMatcha: return "Matcha"
        }
    }

    public var localizationKey: String {
        "\(englishPrimary) \(englishAccent)"
    }

    /// Exact 4-tier mineral/fabric HEX stops (Tier 1 Silk Light -> Tier 4 Obsidian Deep).
    public var tierHexes: [String] {
        switch self {
        case .pureMonochrome: return ["#FFFFFF", "#EFEFF4", "#2C2C32", "#141417"]
        case .cashmereSand:   return ["#F6F1E9", "#DFD1BF", "#9D8C7A", "#2F2721"]
        case .velvetBordeaux: return ["#F6ECEE", "#D5A7B1", "#7E3546", "#2A0E16"]
        case .nordicFjord:    return ["#EDF3F7", "#A3BED0", "#3A617E", "#0F1F2E"]
        case .smokedIris:     return ["#F2EEF6", "#C8BCD6", "#6D5B7E", "#22192B"]
        case .amberDusk:      return ["#FAF2E2", "#E4BE82", "#A66332", "#2C170C"]
        case .champagneSlate: return ["#F9F5EB", "#E2D4B7", "#8B8780", "#242321"]
        case .venetianClay:   return ["#F8ECE4", "#DFB39E", "#A85848", "#3B1E1B"]
        case .silverNoir:     return ["#F5F5F3", "#C4C5C1", "#5A5C60", "#131416"]
        case .obsidianPine:   return ["#E8EFEA", "#8FA89B", "#1E4D45", "#0B1F1C"]
        case .kyotoMatcha:    return ["#F5F3E8", "#C9CFAF", "#68734A", "#252A18"]
        }
    }

    public var tiers: (t1: AetherRGB, t2: AetherRGB, t3: AetherRGB, t4: AetherRGB) {
        let rgb = tierHexes.map(AetherRGB.init(hex:))
        return (rgb[0], rgb[1], rgb[2], rgb[3])
    }

    /// Evaluates the piecewise 4-tier chromatic spline at position `p` in `0.0...1.0`.
    public func resolveTokens(position rawPosition: Double, isDark: Bool) -> AetherThemeTokens {
        let p = max(0, min(1, rawPosition))
        let (t1, t2, t3, t4) = tiers

        if isClassic {
            let stageBg = isDark ? AetherRGB(24, 24, 27) : AetherRGB(245, 245, 248)
            let panelBg = isDark ? AetherRGB(32, 32, 36) : AetherRGB(255, 255, 255)
            let chipBg = isDark ? AetherRGB(52, 54, 62) : AetherRGB(234, 236, 242)
            let ctaRgb = isDark ? AetherRGB(10, 108, 214) : AetherRGB(0, 102, 204)
            let inkPrimary = isDark ? AetherRGB(244, 244, 246) : AetherRGB(20, 20, 24)
            let inkMuted = isDark ? AetherRGB(154, 156, 166) : AetherRGB(96, 100, 110)
            return AetherThemeTokens(
                study: self,
                position: p,
                isDark: isDark,
                t1: t1, t2: t2, t3: t3, t4: t4,
                stageBg: stageBg,
                sidebarBg: isDark ? AetherRGB(20, 20, 23) : AetherRGB(237, 238, 243),
                toolbarBg: isDark ? AetherRGB(29, 29, 33) : AetherRGB(248, 248, 251),
                panelBg: panelBg,
                tileSelectedBg: isDark ? AetherRGB(58, 59, 66) : AetherRGB(226, 229, 238),
                tileHoverBg: isDark ? AetherRGB(40, 41, 47) : AetherRGB(236, 238, 244),
                pillBg: isDark ? AetherRGB(36, 38, 44) : AetherRGB(233, 235, 241),
                panelBorder: isDark ? AetherRGB(48, 50, 58) : AetherRGB(218, 220, 228),
                chipBg: chipBg,
                chipBorder: isDark ? AetherRGB(76, 80, 92) : AetherRGB(202, 206, 216),
                ctaRgb: ctaRgb,
                inkPrimary: inkPrimary,
                inkMuted: inkMuted
            )
        }

        let rawCta: AetherRGB
        if p <= 0.5 {
            rawCta = t4.mix(with: t3, factor: 0.55 + 0.45 * (p / 0.5))
        } else {
            rawCta = t3.mix(with: t2, factor: 0.28 * ((p - 0.5) / 0.5))
        }
        let ctaRgb = rawCta.clampedMaxLuminance(0.165, anchor: t4)

        let stageBg: AetherRGB
        let panelBg: AetherRGB
        let chipBg: AetherRGB
        let tileSelectedBg: AetherRGB
        let tileHoverBg: AetherRGB
        let pillBg: AetherRGB
        let inkPrimary: AetherRGB
        let inkMuted: AetherRGB

        if isDark {
            let baseCharcoal = AetherRGB(14, 14, 17)
            let stageTint = p <= 0.5
                ? t4.mix(with: t3, factor: 0.12 * (p / 0.5))
                : t4.mix(with: t3, factor: 0.12 + 0.10 * ((p - 0.5) / 0.5))
            let panelTint = p <= 0.5
                ? t4.mix(with: t3, factor: 0.30 * (p / 0.5))
                : t4.mix(with: t3, factor: 0.30).mix(with: t4.mix(with: t2, factor: 0.26), factor: (p - 0.5) / 0.5)

            stageBg = baseCharcoal.mix(with: stageTint, factor: 0.28 + 0.22 * p)
            panelBg = AetherRGB(23, 25, 30).mix(with: panelTint, factor: 0.38 + 0.36 * p)
            chipBg = p <= 0.5
                ? t4.mix(with: t3, factor: 0.30 + 0.38 * (p / 0.5))
                : t4.mix(with: t3, factor: 0.68).mix(with: t3.mix(with: t2, factor: 0.44), factor: (p - 0.5) / 0.5)
            tileSelectedBg = panelBg.mix(with: chipBg, factor: 0.56)
            tileHoverBg = stageBg.mix(with: panelBg, factor: 0.78)
            pillBg = stageBg.mix(with: chipBg, factor: 0.36)
            inkPrimary = AetherRGB(245, 246, 248).mix(with: t1, factor: 0.45)
            inkMuted = AetherRGB(158, 162, 170).mix(with: t2, factor: 0.38)
        } else {
            let basePaper = AetherRGB(244, 244, 247)
            let lightTint = t1.mix(with: t2, factor: 0.08 + 0.12 * p)
            stageBg = basePaper.mix(with: lightTint, factor: 0.48 + 0.42 * p)
            panelBg = AetherRGB(255, 255, 255).mix(with: t1.mix(with: t2, factor: 0.20 * p), factor: 0.28 + 0.34 * p)
            chipBg = p <= 0.5
                ? AetherRGB(246, 246, 249).mix(with: t1.mix(with: t2, factor: 0.56), factor: p / 0.5)
                : t1.mix(with: t2, factor: 0.56).mix(with: t2.mix(with: t3, factor: 0.24), factor: (p - 0.5) / 0.5)
            tileSelectedBg = stageBg.mix(with: chipBg, factor: 0.85)
            tileHoverBg = stageBg.mix(with: panelBg, factor: 0.65)
            pillBg = panelBg.mix(with: chipBg, factor: 0.55)
            inkPrimary = AetherRGB(18, 19, 22).mix(with: t4, factor: 0.42)
            inkMuted = AetherRGB(84, 88, 96).mix(with: t4.mix(with: t3, factor: 0.45), factor: 0.40)
        }

        let sidebarBg = isDark
            ? stageBg.mix(with: AetherRGB(10, 11, 14), factor: 0.36)
            : stageBg.mix(with: t2, factor: 0.16)
        let toolbarBg = isDark
            ? stageBg.mix(with: panelBg, factor: 0.55)
            : stageBg.mix(with: AetherRGB(255, 255, 255), factor: 0.55)
        let panelBorder = isDark
            ? panelBg.mix(with: t2.mix(with: t1, factor: 0.35), factor: 0.20 + 0.10 * p)
            : panelBg.mix(with: t3.mix(with: t4, factor: 0.35), factor: 0.18 + 0.08 * p)
        let chipBorder = isDark
            ? chipBg.mix(with: t1, factor: 0.34 + 0.16 * p)
            : chipBg.mix(with: t3, factor: 0.40)

        return AetherThemeTokens(
            study: self,
            position: p,
            isDark: isDark,
            t1: t1, t2: t2, t3: t3, t4: t4,
            stageBg: stageBg,
            sidebarBg: sidebarBg,
            toolbarBg: toolbarBg,
            panelBg: panelBg,
            tileSelectedBg: tileSelectedBg,
            tileHoverBg: tileHoverBg,
            pillBg: pillBg,
            panelBorder: panelBorder,
            chipBg: chipBg,
            chipBorder: chipBorder,
            ctaRgb: ctaRgb,
            inkPrimary: inkPrimary,
            inkMuted: inkMuted
        )
    }
}

/// Resolved semantic color tokens for the active Color Study, spectrum position, and light/dark appearance.
public struct AetherThemeTokens: Equatable, Sendable {
    public let study: AetherColorStudy
    public let position: Double
    public let isDark: Bool

    public let t1: AetherRGB
    public let t2: AetherRGB
    public let t3: AetherRGB
    public let t4: AetherRGB

    public let stageBg: AetherRGB
    public let sidebarBg: AetherRGB
    public let toolbarBg: AetherRGB
    public let panelBg: AetherRGB
    public let tileSelectedBg: AetherRGB
    public let tileHoverBg: AetherRGB
    public let pillBg: AetherRGB
    public let panelBorder: AetherRGB
    public let chipBg: AetherRGB
    public let chipBorder: AetherRGB
    public let ctaRgb: AetherRGB
    public let inkPrimary: AetherRGB
    public let inkMuted: AetherRGB

    public var waveRatio: Double {
        0.14 + 0.72 * position
    }

    public var percentageInt: Int {
        Int((position * 100).rounded())
    }

    public var phaseLocalizationKey: String {
        let pct = percentageInt
        if pct < 32 { return "Obsidian Phase" }
        if pct < 68 { return "Chromatic Phase" }
        return "Silk Light Phase"
    }

    public var stageColor: Color { stageBg.color() }
    public var sidebarColor: Color { sidebarBg.color(opacity: 0.90) }
    public var toolbarColor: Color { toolbarBg.color(opacity: 0.92) }
    public var panelColor: Color { panelBg.color() }
    public var tileSelectedColor: Color { tileSelectedBg.color(opacity: 0.92) }
    public var tileHoverColor: Color { tileHoverBg.color(opacity: 0.85) }
    public var pillColor: Color { pillBg.color(opacity: 0.94) }
    public var panelBorderColor: Color { panelBorder.color() }
    public var chipColor: Color { chipBg.color() }
    public var chipBorderColor: Color { chipBorder.color() }
    public var ctaColor: Color { ctaRgb.color() }
    public var inkPrimaryColor: Color { inkPrimary.color() }
    public var inkMutedColor: Color { inkMuted.color() }
}

/// Parses pasted `host:port` or `[ipv6]:port` inputs in Add/Edit Computer sheets without breaking bare IPv6 literals.
public enum AetherHostPortParser {
    public struct SplitResult: Equatable, Sendable {
        public let host: String
        public let port: String
        public let suggestedProtocol: RemoteDevice.RemoteProtocol?
    }

    public static func splitIfExplicitPort(_ raw: String) -> SplitResult? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(where: \.isWhitespace) else { return nil }

        // Bracketed IPv6 with port: [2001:db8::1]:3389
        if trimmed.hasPrefix("["), let closeBracket = trimmed.firstIndex(of: "]") {
            let afterBracket = trimmed.index(after: closeBracket)
            guard afterBracket < trimmed.endIndex, trimmed[afterBracket] == ":" else { return nil }
            let hostPart = String(trimmed[trimmed.index(after: trimmed.startIndex)..<closeBracket])
            let portPart = String(trimmed[trimmed.index(after: afterBracket)...])
            guard !hostPart.isEmpty, let portNum = UInt16(portPart), portNum > 0 else { return nil }
            return SplitResult(host: hostPart, port: portPart, suggestedProtocol: suggestedProtocol(for: portNum))
        }

        // Single-colon IPv4 or hostname: 10.8.5.251:3389 (ignore multi-colon bare IPv6)
        let colonCount = trimmed.reduce(into: 0) { count, ch in if ch == ":" { count += 1 } }
        guard colonCount == 1, let colon = trimmed.firstIndex(of: ":") else { return nil }
        let hostPart = String(trimmed[..<colon])
        let portPart = String(trimmed[trimmed.index(after: colon)...])
        guard !hostPart.isEmpty, let portNum = UInt16(portPart), portNum > 0 else { return nil }
        return SplitResult(host: hostPart, port: portPart, suggestedProtocol: suggestedProtocol(for: portNum))
    }

    private static func suggestedProtocol(for port: UInt16) -> RemoteDevice.RemoteProtocol? {
        if port == 3389 { return .rdp }
        if port == 5900 { return .rfb }
        return nil
    }
}
