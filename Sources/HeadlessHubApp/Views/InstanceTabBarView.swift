import HeadlessHubCore
import SwiftUI

/// 实例顶部紧凑多标签栏（支持水平滚动、加载指示、主页图标区分与右键操作）
@MainActor
struct InstanceTabBarView: View {
    @Bindable var viewModel: AppViewModel
    let profile: BrowserProfile
    let tabs: [CDPTarget]
    let activeTabID: String?
    @Environment(\.colorScheme) private var colorScheme

    private var theme: ResolvedAppTheme {
        ResolvedAppTheme(settings: viewModel.settings, systemColorScheme: colorScheme)
    }

    var body: some View {
        let resolvedTheme = theme
        HStack(spacing: 6) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(tabs) { target in
                            InstanceTabPill(
                                viewModel: viewModel,
                                profile: profile,
                                target: target,
                                isActive: target.id == activeTabID,
                                canClose: tabs.count > 1,
                                theme: resolvedTheme
                            )
                            .id(target.id)
                        }
                    }
                    .padding(.vertical, 1)
                }
                .onChange(of: activeTabID) { _, newID in
                    guard let newID else { return }
                    withAnimation(.easeOut(duration: 0.15)) {
                        proxy.scrollTo(newID, anchor: .center)
                    }
                }
            }

            NewTabIconButton(accentColor: resolvedTheme.accentColor) {
                Task { await viewModel.newTarget(profile.id) }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .frame(minHeight: 30)
        .background(tabBarBackground(theme: resolvedTheme))
    }

    @ViewBuilder
    private func tabBarBackground(theme: ResolvedAppTheme) -> some View {
        if theme.isColorful {
            Color(nsColor: .windowBackgroundColor)
                .overlay(
                    theme.accentColor
                        .opacity(theme.isDark ? 0.09 : 0.055)
                )
        } else {
            Color(nsColor: .controlBackgroundColor)
                .opacity(theme.isDark ? 0.72 : 0.85)
        }
    }
}

@MainActor
private struct InstanceTabPill: View {
    let viewModel: AppViewModel
    let profile: BrowserProfile
    let target: CDPTarget
    let isActive: Bool
    let canClose: Bool
    let theme: ResolvedAppTheme
    @ViewState private var hovering = false
    @ViewState private var closeHovering = false

    private var isEmbeddedLoading: Bool {
        viewModel.isEmbedded(profile) && viewModel.isEmbeddedTabLoading(target.id, for: profile.id)
    }

    private var isOnHomeSite: Bool {
        !TabNavigationHelper.isBlankURL(target.url)
            && !TabNavigationHelper.isAwayFromHome(currentURL: target.url, initialURL: profile.initialURL)
    }

    private var displayTitle: String {
        TabNavigationHelper.tabDisplayTitle(title: target.title, url: target.url)
    }

    private var tooltipText: String {
        let trimmedURL = target.url.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedURL.isEmpty || trimmedURL == "about:blank" {
            return displayTitle
        }
        if displayTitle == trimmedURL {
            return displayTitle
        }
        return "\(displayTitle)\n\(trimmedURL)"
    }

    var body: some View {
        HStack(spacing: 5) {
            Button {
                Task { await viewModel.selectTarget(target, for: profile.id) }
            } label: {
                HStack(spacing: 5) {
                    tabIcon
                        .frame(width: 12, height: 12)
                    Text(displayTitle)
                        .font(.system(size: 11.5, weight: isActive ? .semibold : .regular))
                        .foregroundStyle(isActive ? Color.primary : Color.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(minWidth: 56, maxWidth: 168, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if canClose {
                Button {
                    Task { await viewModel.closeTarget(target, for: profile.id) }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(isActive || hovering ? Color.secondary : Color.secondary.opacity(0.45))
                        .frame(width: 16, height: 16)
                        .background(
                            Circle()
                                .fill(closeHovering ? Color.primary.opacity(0.10) : Color.clear)
                        )
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("关闭标签页 (⌘W)")
                .onHover { closeHovering = $0 }
            }
        }
        .padding(.leading, 8)
        .padding(.trailing, canClose ? 5 : 9)
        .frame(height: 24)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(pillBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(pillBorder, lineWidth: 1)
        )
        .onHover { hovering = $0 }
        .help(tooltipText)
        .contextMenu {
            Button("刷新标签页", systemImage: "arrow.clockwise") {
                Task {
                    if !isActive {
                        await viewModel.selectTarget(target, for: profile.id)
                    }
                    await viewModel.reload(profile.id)
                }
            }
            Button("新建标签页", systemImage: "plus") {
                Task { await viewModel.newTarget(profile.id) }
            }
            if canClose {
                Divider()
                Button("关闭此标签页", systemImage: "xmark") {
                    Task { await viewModel.closeTarget(target, for: profile.id) }
                }
                Button("关闭其他标签页", systemImage: "xmark.circle") {
                    Task { await viewModel.closeOtherTargets(keeping: target, for: profile.id) }
                }
            }
        }
    }

    @ViewBuilder
    private var tabIcon: some View {
        if isEmbeddedLoading {
            ProgressView()
                .controlSize(.mini)
                .scaleEffect(0.72)
        } else if isOnHomeSite {
            Image(systemName: "house.fill")
                .font(.system(size: 10.5))
                .foregroundStyle(isActive ? theme.accentColor : Color.secondary)
        } else {
            Image(systemName: "globe")
                .font(.system(size: 10.5))
                .foregroundStyle(isActive ? theme.accentColor : Color.secondary)
        }
    }

    private var pillBackground: Color {
        if isActive {
            if theme.isColorful {
                return theme.accentColor.opacity(theme.isDark ? 0.24 : 0.14)
            }
            return Color(nsColor: .windowBackgroundColor)
        }
        if hovering {
            return Color.primary.opacity(theme.isDark ? 0.08 : 0.06)
        }
        return Color.primary.opacity(theme.isDark ? 0.035 : 0.025)
    }

    private var pillBorder: Color {
        if isActive {
            return theme.isColorful
                ? theme.accentColor.opacity(theme.isDark ? 0.50 : 0.35)
                : Color.primary.opacity(theme.isDark ? 0.18 : 0.14)
        }
        return Color.primary.opacity(hovering ? 0.10 : 0.04)
    }
}

@MainActor
private struct NewTabIconButton: View {
    let accentColor: Color
    let action: () -> Void
    @ViewState private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "plus")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(hovering ? accentColor : Color.secondary)
                .frame(width: 22, height: 22)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(hovering ? accentColor.opacity(0.14) : Color.clear)
                )
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .help("新建标签页 (⌘T)")
        .onHover { hovering = $0 }
    }
}
