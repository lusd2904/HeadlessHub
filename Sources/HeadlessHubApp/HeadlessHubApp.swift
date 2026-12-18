import HeadlessHubCore
import SwiftUI

@main
@MainActor
struct HeadlessHubApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup("GhostDeck", id: "main") {
            ContentView(viewModel: appDelegate.viewModel, appDelegate: appDelegate)
                .frame(minWidth: SidebarLayoutMetrics.minWindowWidth, minHeight: SidebarLayoutMetrics.minWindowHeight)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1180, height: 760)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("新建实例") { appDelegate.viewModel.newProfile() }
                    .keyboardShortcut("n", modifiers: .command)
                Button("批量多开") { appDelegate.viewModel.showsBatchCreate = true }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
            }
            CommandGroup(replacing: .sidebar) {
                Button(appDelegate.viewModel.isSidebarCollapsed ? "展开侧边栏" : "收起侧边栏为图标栏") {
                    appDelegate.viewModel.toggleSidebarCollapsed()
                }
                .keyboardShortcut("s", modifiers: [.command, .option])
            }
            CommandMenu("实例") {
                Button("刷新当前网页") {
                    if let id = appDelegate.viewModel.selectedID {
                        Task { await appDelegate.viewModel.reload(id) }
                    } else {
                        Task { await appDelegate.viewModel.refreshAllScreenshots() }
                    }
                }.keyboardShortcut("r", modifiers: .command)
                Button("新建标签页") {
                    if let id = appDelegate.viewModel.selectedID {
                        Task { await appDelegate.viewModel.newTarget(id) }
                    }
                }
                .keyboardShortcut("t", modifiers: .command)
                .disabled(appDelegate.viewModel.selectedID.map { appDelegate.viewModel.runtime($0).status != .running } ?? true)
                Button("关闭当前标签页") {
                    if let id = appDelegate.viewModel.selectedID,
                       let target = appDelegate.viewModel.activeTarget(id) {
                        Task { await appDelegate.viewModel.closeTarget(target, for: id) }
                    }
                }
                .disabled(appDelegate.viewModel.selectedID.map {
                    appDelegate.viewModel.runtime($0).status != .running || appDelegate.viewModel.pageTargets($0).count <= 1
                } ?? true)
                Button("上一个标签页") {
                    if let id = appDelegate.viewModel.selectedID {
                        Task { await appDelegate.viewModel.selectAdjacentTarget(id, delta: -1) }
                    }
                }
                .keyboardShortcut("[", modifiers: [.command, .shift])
                .disabled(appDelegate.viewModel.selectedID.map {
                    appDelegate.viewModel.runtime($0).status != .running || appDelegate.viewModel.pageTargets($0).count <= 1
                } ?? true)
                Button("下一个标签页") {
                    if let id = appDelegate.viewModel.selectedID {
                        Task { await appDelegate.viewModel.selectAdjacentTarget(id, delta: 1) }
                    }
                }
                .keyboardShortcut("]", modifiers: [.command, .shift])
                .disabled(appDelegate.viewModel.selectedID.map {
                    appDelegate.viewModel.runtime($0).status != .running || appDelegate.viewModel.pageTargets($0).count <= 1
                } ?? true)
                Button("回到初始页") {
                    if let id = appDelegate.viewModel.selectedID {
                        Task { await appDelegate.viewModel.goHome(id) }
                    }
                }
                .keyboardShortcut("h", modifiers: [.command, .shift])
                .disabled(appDelegate.viewModel.selectedID.map { appDelegate.viewModel.runtime($0).status != .running } ?? true)
                Divider()
                Button("后退上一页") {
                    if let id = appDelegate.viewModel.selectedID {
                        Task { await appDelegate.viewModel.goBack(id) }
                    }
                }
                .keyboardShortcut("[", modifiers: .command)
                .disabled(appDelegate.viewModel.selectedID.map { appDelegate.viewModel.runtime($0).status != .running } ?? true)
                Button("前进下一页") {
                    if let id = appDelegate.viewModel.selectedID {
                        Task { await appDelegate.viewModel.goForward(id) }
                    }
                }
                .keyboardShortcut("]", modifiers: .command)
                .disabled(appDelegate.viewModel.selectedID.map { appDelegate.viewModel.runtime($0).status != .running } ?? true)
                Button("挂起当前实例") {
                    if let id = appDelegate.viewModel.selectedID {
                        Task { await appDelegate.viewModel.suspend(id) }
                    }
                }
                .disabled(appDelegate.viewModel.selectedID.map { appDelegate.viewModel.runtime($0).status != .running } ?? true)
                Button("全部唤醒已挂起实例") {
                    Task { await appDelegate.viewModel.resumeAllSuspended() }
                }
                .disabled(appDelegate.viewModel.suspendedCount == 0)
                Divider()
                Button("搜索实例") { appDelegate.viewModel.requestSearchFocus() }
                    .keyboardShortcut("k", modifiers: .command)
                Button("显示当前浏览器窗口") {
                    if let id = appDelegate.viewModel.selectedID {
                        appDelegate.viewModel.focusBrowserWindow(id)
                    }
                }.keyboardShortcut("o", modifiers: [.command, .shift])
                Button("查看下载列表") {
                    appDelegate.viewModel.showsDownloadsPopover.toggle()
                }.keyboardShortcut("l", modifiers: [.command, .option])
                Button(appDelegate.viewModel.showsInspectorPanels ? "隐藏信息与调试栏" : "显示信息与调试栏") {
                    appDelegate.viewModel.showsInspectorPanels.toggle()
                }.keyboardShortcut("i", modifiers: [.command, .option])
            }
            CommandMenu("皮肤") {
                Button("打开多彩皮肤面板…") {
                    appDelegate.viewModel.openThemeSettingsPopover()
                }
                .keyboardShortcut("t", modifiers: [.command, .shift])
                Divider()
                ForEach(AppSkin.allCases) { skin in
                    Button((appDelegate.viewModel.settings.skin == skin ? "✓ " : "") + "\(skin.displayName)（\(skin.subtitle)）") {
                        appDelegate.viewModel.applySkin(skin)
                    }
                }
                Divider()
                ForEach(AppAppearanceMode.allCases) { mode in
                    Button((appDelegate.viewModel.settings.appearanceMode == mode ? "✓ " : "") + "外观：" + mode.displayName) {
                        appDelegate.viewModel.applyAppearanceMode(mode)
                    }
                }
            }
        }

        Settings {
            ThemedSettingsScene(viewModel: appDelegate.viewModel)
        }
    }
}

@MainActor
private struct ThemedSettingsScene: View {
    @Bindable var viewModel: AppViewModel
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let theme = ResolvedAppTheme(settings: viewModel.settings, systemColorScheme: colorScheme)
        SettingsView(viewModel: viewModel)
            .frame(width: 640, height: 660)
            .tint(theme.accentColor)
            .preferredColorScheme(theme.preferredColorScheme)
    }
}
