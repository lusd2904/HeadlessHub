import SwiftUI

@main
@MainActor
struct HeadlessHubApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup("HeadlessHub", id: "main") {
            ContentView(viewModel: appDelegate.viewModel, appDelegate: appDelegate)
                .frame(minWidth: 960, minHeight: 620)
        }
        .defaultSize(width: 1180, height: 760)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("新建实例") { appDelegate.viewModel.newProfile() }
                    .keyboardShortcut("n", modifiers: .command)
                Button("批量多开") { appDelegate.viewModel.showsBatchCreate = true }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
            }
            CommandMenu("实例") {
                Button("刷新当前实例画面") {
                    if let id = appDelegate.viewModel.selectedID {
                        Task { await appDelegate.viewModel.capture(id) }
                    } else {
                        Task { await appDelegate.viewModel.refreshAllScreenshots() }
                    }
                }.keyboardShortcut("r", modifiers: .command)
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
                Button("搜索实例") { appDelegate.viewModel.focusSearchRequest = UUID() }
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
        }

        Settings {
            SettingsView(viewModel: appDelegate.viewModel)
                .frame(width: 640, height: 640)
        }
    }
}
