import Foundation

public struct SkinRGB: Equatable, Hashable, Codable, Sendable {
    public var r: Double
    public var g: Double
    public var b: Double

    public init(r: Double, g: Double, b: Double) {
        self.r = min(max(r, 0), 1)
        self.g = min(max(g, 0), 1)
        self.b = min(max(b, 0), 1)
    }
}

public enum SkinHexColor: Sendable {
    public static let defaultCustomHex = "#7C3AED"
    public static let presetCustomHexes: [String] = [
        "#2563EB",
        "#7C3AED",
        "#DB2777",
        "#EA580C",
        "#059669",
        "#D97706"
    ]

    public static func parseHex(_ raw: String) -> SkinRGB? {
        var clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.hasPrefix("#") {
            clean.removeFirst()
        }
        guard clean.count == 6, clean.allSatisfy(\.isHexDigit) else {
            return nil
        }
        let start = clean.startIndex
        let mid1 = clean.index(start, offsetBy: 2)
        let mid2 = clean.index(mid1, offsetBy: 2)
        guard let r = UInt8(clean[start..<mid1], radix: 16),
              let g = UInt8(clean[mid1..<mid2], radix: 16),
              let b = UInt8(clean[mid2...], radix: 16) else {
            return nil
        }
        return SkinRGB(
            r: Double(r) / 255.0,
            g: Double(g) / 255.0,
            b: Double(b) / 255.0
        )
    }

    public static func normalizedHex(_ raw: String?) -> String? {
        guard let raw, let rgb = parseHex(raw) else { return nil }
        return formatHex(rgb)
    }

    public static func formatHex(_ rgb: SkinRGB) -> String {
        let r = Int((min(max(rgb.r, 0), 1) * 255.0).rounded())
        let g = Int((min(max(rgb.g, 0), 1) * 255.0).rounded())
        let b = Int((min(max(rgb.b, 0), 1) * 255.0).rounded())
        return String(format: "#%02X%02X%02X", r, g, b)
    }

    public static func deriveSecondary(from rgb: SkinRGB) -> SkinRGB {
        let (h, s, v) = rgbToHSB(rgb)
        var nextHue = h + (38.0 / 360.0)
        if nextHue >= 1.0 {
            nextHue -= 1.0
        }
        let nextSat = min(max(s > 0.05 ? s : 0.48, 0.45), 0.90)
        let nextBri = min(max(v, 0.52), 0.92)
        return hsbToRGB(h: nextHue, s: nextSat, b: nextBri)
    }

    private static func rgbToHSB(_ rgb: SkinRGB) -> (Double, Double, Double) {
        let r = rgb.r
        let g = rgb.g
        let b = rgb.b
        let maxV = max(r, g, b)
        let minV = min(r, g, b)
        let delta = maxV - minV

        let brightness = maxV
        let saturation = maxV > 0 ? (delta / maxV) : 0

        var hue: Double = 0
        if delta > 0 {
            if maxV == r {
                hue = ((g - b) / delta).truncatingRemainder(dividingBy: 6)
            } else if maxV == g {
                hue = (b - r) / delta + 2
            } else {
                hue = (r - g) / delta + 4
            }
            hue /= 6
            if hue < 0 {
                hue += 1
            }
        }
        return (hue, saturation, brightness)
    }

    private static func hsbToRGB(h: Double, s: Double, b: Double) -> SkinRGB {
        let c = b * s
        let huePrime = (h * 6.0).truncatingRemainder(dividingBy: 6.0)
        let x = c * (1.0 - abs(huePrime.truncatingRemainder(dividingBy: 2.0) - 1.0))
        let m = b - c

        let (r1, g1, b1): (Double, Double, Double)
        switch huePrime {
        case 0..<1: (r1, g1, b1) = (c, x, 0)
        case 1..<2: (r1, g1, b1) = (x, c, 0)
        case 2..<3: (r1, g1, b1) = (0, c, x)
        case 3..<4: (r1, g1, b1) = (0, x, c)
        case 4..<5: (r1, g1, b1) = (x, 0, c)
        default: (r1, g1, b1) = (c, 0, x)
        }
        return SkinRGB(r: r1 + m, g: g1 + m, b: b1 + m)
    }
}

public enum AppAppearanceMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case system
    case light
    case dark

    public var id: Self { self }

    public var displayName: String {
        switch self {
        case .system: "跟随系统"
        case .light: "浅色"
        case .dark: "深色"
        }
    }
}

public enum AppSkin: String, Codable, CaseIterable, Identifiable, Sendable {
    case system
    case aurora
    case ocean
    case forest
    case sakura
    case sunset
    case cyber
    case obsidianGold
    case custom

    public var id: Self { self }

    public var displayName: String {
        switch self {
        case .system: "原生质感"
        case .aurora: "极光紫蓝"
        case .ocean: "深海蔚蓝"
        case .forest: "翡翠森绿"
        case .sakura: "樱花粉霞"
        case .sunset: "落日琥珀"
        case .cyber: "赛博霓虹"
        case .obsidianGold: "曜石流金"
        case .custom: "自定义多彩"
        }
    }

    public var subtitle: String {
        switch self {
        case .system: "跟随系统"
        case .aurora: "紫青流光"
        case .ocean: "清爽海风"
        case .forest: "清新护眼"
        case .sakura: "柔粉晚霞"
        case .sunset: "暖橘晚照"
        case .cyber: "霓虹电光"
        case .obsidianGold: "轻奢暖金"
        case .custom: "随心调色"
        }
    }

    public func accentRGB(customHex: String = SkinHexColor.defaultCustomHex) -> SkinRGB {
        switch self {
        case .system: SkinRGB(r: 0.000, g: 0.478, b: 1.000)       // #007AFF
        case .aurora: SkinRGB(r: 0.388, g: 0.400, b: 0.945)       // #6366F1
        case .ocean: SkinRGB(r: 0.008, g: 0.518, b: 0.780)        // #0284C7
        case .forest: SkinRGB(r: 0.020, g: 0.588, b: 0.412)       // #059669
        case .sakura: SkinRGB(r: 0.925, g: 0.282, b: 0.600)       // #EC4899
        case .sunset: SkinRGB(r: 0.918, g: 0.345, b: 0.047)       // #EA580C
        case .cyber: SkinRGB(r: 0.851, g: 0.275, b: 0.937)        // #D946EF
        case .obsidianGold: SkinRGB(r: 0.851, g: 0.467, b: 0.024) // #D97706
        case .custom:
            SkinHexColor.parseHex(customHex)
                ?? SkinHexColor.parseHex(SkinHexColor.defaultCustomHex)
                ?? SkinRGB(r: 0.486, g: 0.227, b: 0.929)
        }
    }

    public func secondaryRGB(customHex: String = SkinHexColor.defaultCustomHex) -> SkinRGB {
        switch self {
        case .system: SkinRGB(r: 0.353, g: 0.784, b: 0.980)       // #5AC8FA
        case .aurora: SkinRGB(r: 0.024, g: 0.714, b: 0.831)       // #06B6D4
        case .ocean: SkinRGB(r: 0.051, g: 0.580, b: 0.533)        // #0D9488
        case .forest: SkinRGB(r: 0.078, g: 0.722, b: 0.651)       // #14B8A6
        case .sakura: SkinRGB(r: 0.984, g: 0.443, b: 0.522)       // #FB7185
        case .sunset: SkinRGB(r: 0.882, g: 0.114, b: 0.282)       // #E11D48
        case .cyber: SkinRGB(r: 0.024, g: 0.714, b: 0.831)        // #06B6D4
        case .obsidianGold: SkinRGB(r: 0.706, g: 0.325, b: 0.035) // #B45309
        case .custom:
            SkinHexColor.deriveSecondary(from: accentRGB(customHex: customHex))
        }
    }

    public func sidebarTintOpacity(isDark: Bool) -> Double {
        guard self != .system else { return 0 }
        return isDark ? 0.30 : 0.20
    }

    public func canvasTintOpacity(isDark: Bool) -> Double {
        guard self != .system else { return 0 }
        return isDark ? 0.13 : 0.07
    }
}
