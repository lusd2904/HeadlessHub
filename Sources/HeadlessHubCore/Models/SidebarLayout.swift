import Foundation

public enum SidebarLayoutMetrics: Sendable {
    public static let railWidth: Double = 64
    public static let minExpandedWidth: Double = 156
    public static let defaultExpandedWidth: Double = 240
    public static let maxExpandedWidth: Double = 460
    public static let collapseSnapThreshold: Double = 116
    public static let minDetailWidth: Double = 220
    public static let minWindowWidth: Double = 340
    public static let minWindowHeight: Double = 360
    public static let titlebarHeight: Double = 34

    public struct DisplayState: Equatable, Sendable {
        public let isShowingRail: Bool
        public let width: Double

        public init(isShowingRail: Bool, width: Double) {
            self.isShowingRail = isShowingRail
            self.width = width
        }
    }

    public struct DragResult: Equatable, Sendable {
        public let isCollapsed: Bool
        public let width: Double

        public init(isCollapsed: Bool, width: Double) {
            self.isCollapsed = isCollapsed
            self.width = width
        }
    }

    public static func maxAllowedExpandedWidth(for containerWidth: Double) -> Double {
        guard containerWidth > 0 else { return maxExpandedWidth }
        return min(maxExpandedWidth, max(minExpandedWidth, containerWidth - minDetailWidth))
    }

    public static func resolveDisplayState(
        preferredWidth: Double,
        isCollapsed: Bool,
        containerWidth: Double
    ) -> DisplayState {
        if isCollapsed {
            return DisplayState(isShowingRail: true, width: railWidth)
        }
        if containerWidth > 0, (containerWidth - minDetailWidth) < minExpandedWidth {
            return DisplayState(isShowingRail: true, width: railWidth)
        }
        let maxAllowed = maxAllowedExpandedWidth(for: containerWidth)
        let clamped = min(max(preferredWidth, minExpandedWidth), maxAllowed)
        return DisplayState(isShowingRail: false, width: clamped)
    }

    public static func dragUpdate(
        startWidth: Double,
        deltaX: Double,
        containerWidth: Double
    ) -> DragResult {
        let proposed = startWidth + deltaX
        if proposed < collapseSnapThreshold {
            return DragResult(isCollapsed: true, width: railWidth)
        }
        let maxAllowed = maxAllowedExpandedWidth(for: containerWidth)
        let clamped = min(max(proposed, minExpandedWidth), maxAllowed)
        return DragResult(isCollapsed: false, width: clamped)
    }
}

public enum ProfileBadgeFormatter: Sendable {
    public static func monogram(for name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "?" }

        let base: String
        if let atIndex = trimmed.firstIndex(of: "@") {
            let prefix = String(trimmed[..<atIndex]).trimmingCharacters(in: .whitespacesAndNewlines)
            base = prefix.isEmpty ? trimmed : prefix
        } else {
            base = trimmed
        }

        let separators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "._-/"))
        let tokens = base
            .components(separatedBy: separators)
            .filter { !$0.isEmpty }

        guard let firstToken = tokens.first else {
            return "?"
        }

        if tokens.count >= 2 {
            let secondToken = tokens[1]
            let firstChar = String(firstToken.prefix(1)).uppercased()
            if (1...2).contains(secondToken.count), secondToken.allSatisfy({ $0.isASCII && $0.isNumber }) {
                return firstChar + secondToken
            }
            let secondChar = String(secondToken.prefix(1)).uppercased()
            return firstChar + secondChar
        }

        let trailingDigitsRev = firstToken.reversed().prefix(while: { $0.isASCII && $0.isNumber })
        let trailingDigits = String(trailingDigitsRev.reversed())
        let prefixCount = firstToken.count - trailingDigits.count
        if prefixCount > 0, (1...2).contains(trailingDigits.count) {
            let firstChar = String(firstToken.prefix(1)).uppercased()
            return firstChar + trailingDigits
        }

        return String(firstToken.prefix(2)).uppercased()
    }

    public static func shortLabel(for name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if let atIndex = trimmed.firstIndex(of: "@") {
            let prefix = String(trimmed[..<atIndex]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !prefix.isEmpty {
                return prefix
            }
        }
        return trimmed
    }

    public static func colorIndex(for id: UUID, paletteCount: Int) -> Int {
        guard paletteCount > 0 else { return 0 }
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in id.uuidString.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return Int(hash % UInt64(paletteCount))
    }

    public static func hostLabel(for urlString: String) -> String {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let host = URL(string: trimmed)?.host,
              !host.isEmpty else {
            return ""
        }
        if host.lowercased().hasPrefix("www.") {
            return String(host.dropFirst(4))
        }
        return host
    }
}
