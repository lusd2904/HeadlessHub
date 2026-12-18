import AppKit
import HeadlessHubCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let viewModel: AppViewModel
    private let processManager: any BrowserProcessManaging
    private var statusItem: NSStatusItem?
    var openMainWindowAction: (() -> Void)?
    private var keyDownMonitor: Any?

    private var isPerformingTermination = false
    private var allowImmediateTerminate = false
    private var terminationCompleted = false

    override init() {
        let detector = EngineDetector()
        let profileStore = ProfileStore(baseDirectoryURL: nil)
        let portAllocator = PortAllocator()
        let cdpClient = CDPClient(session: .shared, requestTimeout: 15)
        let manager = BrowserProcessManager(cdpClient: cdpClient, portAllocator: portAllocator, profileStore: profileStore)
        processManager = manager
        viewModel = AppViewModel(engineDetector: detector, profileStore: profileStore, processManager: manager, cdpClient: cdpClient)
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        setupMenuBarItem()
        installKeyDownMonitor()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !viewModel.settings.closeWindowHidesToMenuBar
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            showMainWindow()
            return false
        }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        removeKeyDownMonitor()
        guard !terminationCompleted else { return }
        viewModel.embeddedBrowserManager.stopAll()
        if !viewModel.settings.keepChromiumRunningOnQuit {
            processManager.terminateAllSynchronously()
        }
    }

    private func installKeyDownMonitor() {
        guard keyDownMonitor == nil else { return }
        keyDownMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let key = event.charactersIgnoringModifiers?.lowercased()
            guard flags == .command, key == "w" else {
                return event
            }
            let handled = MainActor.assumeIsolated {
                self?.handleCommandW() ?? false
            }
            return handled ? nil : event
        }
    }

    private func removeKeyDownMonitor() {
        if let keyDownMonitor {
            NSEvent.removeMonitor(keyDownMonitor)
            self.keyDownMonitor = nil
        }
    }

    private func handleCommandW() -> Bool {
        guard !viewModel.showsSettingsPopover,
              !viewModel.showsDownloadsPopover,
              let keyWindow = NSApp.keyWindow,
              keyWindow.canBecomeMain,
              !(keyWindow is NSPanel),
              keyWindow.identifier?.rawValue != "com_apple_SwiftUI_Settings_window",
              keyWindow.attachedSheet == nil,
              viewModel.selection != .docker,
              let selectedID = viewModel.selectedID,
              viewModel.runtime(selectedID).status == .running else {
            return false
        }
        let targets = viewModel.pageTargets(selectedID)
        guard targets.count > 1,
              let active = viewModel.activeTarget(selectedID) else {
            return false
        }
        Task { @MainActor [weak self] in
            await self?.viewModel.closeTarget(active, for: selectedID)
        }
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if allowImmediateTerminate {
            return .terminateNow
        }
        if isPerformingTermination {
            return .terminateLater
        }
        if viewModel.settings.confirmOnQuitWithRunningInstances,
           viewModel.runtimes.values.contains(where: { $0.status == .running }) {
            let alert = NSAlert()
            alert.messageText = "仍有浏览器实例正在运行"
            alert.informativeText = viewModel.settings.keepChromiumRunningOnQuit
                ? "退出应用前将保存全部会话与登录快照；外部 Chromium 实例会保持后台运行以便下次重连。"
                : "退出应用前将自动保存会话与挂起快照，并优雅关闭运行中的实例。"
            alert.addButton(withTitle: "保存状态并退出")
            alert.addButton(withTitle: "取消")
            if alert.runModal() != .alertFirstButtonReturn {
                return .terminateCancel
            }
        }
        isPerformingTermination = true
        Task { @MainActor [weak self, weak sender] in
            try? await Task.sleep(for: .seconds(4.5))
            guard let self, let sender else { return }
            self.completeTermination(sender)
        }
        Task { @MainActor [weak self, weak sender] in
            guard let self else { return }
            await self.viewModel.prepareForTermination()
            if let sender {
                self.completeTermination(sender)
            }
        }
        return .terminateLater
    }

    private func completeTermination(_ sender: NSApplication) {
        guard !terminationCompleted else { return }
        terminationCompleted = true
        allowImmediateTerminate = true
        sender.reply(toApplicationShouldTerminate: true)
    }

    private func setupMenuBarItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.image = NSImage(systemSymbolName: "macwindow.on.rectangle", accessibilityDescription: "GhostDeck")
            button.toolTip = "GhostDeck 多开隔离浏览器"
        }
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let summary = NSMenuItem(
            title: "运行中 \(viewModel.runningCount) · 已挂起 \(viewModel.suspendedCount) · 共 \(viewModel.profiles.count) 个实例",
            action: nil,
            keyEquivalent: ""
        )
        summary.isEnabled = false
        menu.addItem(summary)
        menu.addItem(.separator())

        let showItem = NSMenuItem(title: "打开 GhostDeck 主窗口", action: #selector(handleShowMainWindow), keyEquivalent: "")
        showItem.target = self
        menu.addItem(showItem)

        if viewModel.runningCount > 0 {
            let suspendItem = NSMenuItem(title: "全部挂起并释放内存", action: #selector(handleSuspendAll), keyEquivalent: "")
            suspendItem.target = self
            menu.addItem(suspendItem)
        }
        if viewModel.suspendedCount > 0 {
            let resumeItem = NSMenuItem(title: "全部唤醒已挂起实例", action: #selector(handleResumeAll), keyEquivalent: "")
            resumeItem.target = self
            menu.addItem(resumeItem)
        }

        let downloadsItem = NSMenuItem(title: "打开本地下载文件夹", action: #selector(handleOpenDownloadsFolder), keyEquivalent: "")
        downloadsItem.target = self
        menu.addItem(downloadsItem)

        menu.addItem(.separator())
        let quitItem = NSMenuItem(title: "保存会话并彻底退出", action: #selector(handleQuitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }

    func showMainWindow() {
        if let mainWindow = NSApp.windows.first(where: {
            $0.canBecomeMain && !($0 is NSPanel) && $0.identifier?.rawValue != "com_apple_SwiftUI_Settings_window"
        }) {
            mainWindow.deminiaturize(nil)
            mainWindow.makeKeyAndOrderFront(nil)
        } else {
            openMainWindowAction?()
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func handleShowMainWindow() {
        showMainWindow()
    }

    @objc private func handleSuspendAll() {
        Task { @MainActor [weak self] in
            await self?.viewModel.suspendAll()
        }
    }

    @objc private func handleResumeAll() {
        Task { @MainActor [weak self] in
            await self?.viewModel.resumeAllSuspended()
        }
    }

    @objc private func handleOpenDownloadsFolder() {
        viewModel.openDownloadsFolder()
    }

    @objc private func handleQuitApp() {
        NSApp.terminate(nil)
    }
}
