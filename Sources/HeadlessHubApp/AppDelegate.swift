import AppKit
import HeadlessHubCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let viewModel: AppViewModel
    private let processManager: any BrowserProcessManaging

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
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationWillTerminate(_ notification: Notification) {
        viewModel.embeddedBrowserManager.stopAll()
        processManager.terminateAllSynchronously()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard viewModel.settings.confirmOnQuitWithRunningInstances,
              viewModel.runtimes.values.contains(where: { $0.status == .running }) else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "仍有浏览器实例正在运行"
        alert.informativeText = "退出应用将关闭所有运行中的浏览器实例。"
        alert.addButton(withTitle: "退出并关闭实例")
        alert.addButton(withTitle: "取消")
        return alert.runModal() == .alertFirstButtonReturn ? .terminateNow : .terminateCancel
    }
}
