import Foundation

/// 实例内部标签栏显示策略
public enum AppTabBarDisplayMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case autoWhenMultiple
    case always

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .autoWhenMultiple: "仅多标签时显示"
        case .always: "始终显示标签栏"
        }
    }

    public var shortLabel: String {
        switch self {
        case .autoWhenMultiple: "自动"
        case .always: "常显"
        }
    }
}

/// 实例多标签导航与初始主页识别辅助工具
public enum TabNavigationHelper: Sendable {
    private static let placeholderTitles: Set<String> = ["空白标签页", "新标签页", "网页"]

    /// 归一化实例初始主页 URL，空值默认回退到 hark.com
    public static func normalizedHomeURL(for initialURL: String) -> String {
        LaunchArgumentsBuilder.normalizedURLString(initialURL) ?? "https://hark.com"
    }

    /// 提取用于比对与展示的标准化域名（小写并去除 www. 前缀）
    public static func normalizedHost(for urlString: String) -> String {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let normalized = LaunchArgumentsBuilder.normalizedURLString(trimmed),
              let host = URL(string: normalized)?.host?.lowercased(),
              !host.isEmpty else {
            return ""
        }
        if host.hasPrefix("www.") {
            return String(host.dropFirst(4))
        }
        return host
    }

    /// 判断地址是否为空白页或 about: 协议页面
    public static func isBlankURL(_ urlString: String) -> Bool {
        let lower = urlString.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower.isEmpty || lower == "about:blank" || lower.hasPrefix("about:")
    }

    /// 判断当前页面是否已离开实例配置的初始域名（同域名、www. 与子域名视为仍在主页站点内）
    public static func isAwayFromHome(currentURL: String?, initialURL: String) -> Bool {
        guard let currentURL, !isBlankURL(currentURL) else {
            return false
        }
        let homeHost = normalizedHost(for: normalizedHomeURL(for: initialURL))
        let currentHost = normalizedHost(for: currentURL)
        guard !homeHost.isEmpty, !currentHost.isEmpty else {
            return false
        }
        if currentHost == homeHost || currentHost.hasSuffix("." + homeHost) {
            return false
        }
        return true
    }

    /// 获取回主页按钮的简短展示名称
    public static func homeDisplayLabel(for initialURL: String) -> String {
        let host = normalizedHost(for: normalizedHomeURL(for: initialURL))
        return host.isEmpty ? "主页" : host
    }

    /// 判断当前状态下是否应展示实例顶部多标签栏
    public static func shouldShowTabBar(
        isRunning: Bool,
        tabCount: Int,
        displayMode: AppTabBarDisplayMode,
        showsInspectorPanels: Bool
    ) -> Bool {
        guard isRunning else { return false }
        if showsInspectorPanels { return true }
        switch displayMode {
        case .autoWhenMultiple:
            return tabCount > 1
        case .always:
            return tabCount >= 1
        }
    }

    /// 生成标签页胶囊的展示标题（过滤占位文案，必要时回退域名）
    public static func tabDisplayTitle(title: String, url: String) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, !placeholderTitles.contains(trimmed) {
            return trimmed
        }
        let host = normalizedHost(for: url)
        if !host.isEmpty {
            return host
        }
        return "新标签页"
    }
}
