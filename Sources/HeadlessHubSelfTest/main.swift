import Foundation
import Darwin
import HeadlessHubCore

private struct TestFailure: Error, CustomStringConvertible {
    let message: String
    var description: String { message }
}

struct HeadlessHubSelfTest {
    static func run() async {
        let tests: [(String, () async throws -> Void)] = [
            ("引擎探测", testEngineDetection),
            ("端口分配与冲突规避", testPortAllocation),
            ("配置存储往返一致性", testProfileStoreRoundTrip),
            ("启动参数构造", testLaunchArgumentsBuilder),
            ("真实多无头浏览器并发端到端", testMultiHeadlessE2E),
            ("会话挂起快照、Cookie 快照与新版设置向后兼容", testSessionSnapshotAndSettingsCompat),
            ("无头 Chromium 本地下载直存与脱离重连验证", testChromiumDownloadAndDetachReattach),
            ("实例拖拽排序与置顶持久化", testProfileOrderingAndPersistence),
            ("侧栏伸缩布局计算与实例微缩徽章格式化", testSidebarLayoutAndProfileBadgeFormatter),
            ("多彩皮肤色板解析与持久化兼容性", testAppThemeAndSkinPersistence),
            ("多标签显隐策略、主页域名识别与设置兼容", testTabNavigationAndDisplayMode)
        ]
        var passed = 0
        print("HeadlessHub 自测开始（共 \(tests.count) 组）")
        for (index, test) in tests.enumerated() {
            do {
                try await test.1()
                passed += 1
                print("✅ 测试 \(index + 1)：\(test.0) 通过")
            } catch {
                print("❌ 测试 \(index + 1)：\(test.0) 失败：\(error)")
                print("自测结束：通过 \(passed)/\(tests.count)，进程将以非 0 状态退出。")
                exit(1)
            }
        }
        print("🎉 自测全部通过：\(passed)/\(tests.count)")
    }

    private static func check(_ condition: Bool, _ message: String) throws {
        guard condition else { throw TestFailure(message: message) }
    }

    private static func testEngineDetection() async throws {
        let detector = EngineDetector()
        let engines = await detector.detectEngines(customPaths: [])
        try check(engines.contains(where: { $0.isAvailable }), "未探测到任何可用浏览器引擎")
        try check(engines.first?.kind == .embeddedWebKit, "默认第一引擎应为内置原生 WebKit 引擎")
        try check(engines.first?.executablePath == BrowserEngine.embeddedWebKitPath, "内置引擎路径不正确")
        try check(engines.first?.isAvailable == true && engines.first?.isEmbedded == true, "内置引擎状态标记不正确")
        let inspected = await detector.inspectEngine(at: BrowserEngine.embeddedWebKitPath)
        try check(inspected?.kind == .embeddedWebKit, "inspectEngine 未正确识别内置 WebKit 路径")
        for engine in engines {
            if engine.name.localizedCaseInsensitiveContains("chrome-headless-shell") || engine.kind == .chromeHeadlessShell {
                try check(engine.isHeadlessOnly, "chrome-headless-shell 必须标记为无头专用")
                try check(engine.kind == .chromeHeadlessShell, "chrome-headless-shell 引擎类型不正确")
            }
            if engine.name == "Google Chrome" || engine.name == "Google Chrome for Testing" || engine.kind == .googleChrome || engine.kind == .chromeForTesting {
                try check(!engine.isHeadlessOnly, "图形版 Chrome 不应标记为无头专用")
            }
        }
    }

    private static func testPortAllocation() async throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        try check(fd >= 0, "无法创建临时监听 socket")
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        var bindResult: Int32 = -1
        for _ in 0..<32 {
            address.sin_port = UInt16(Int.random(in: 20_000...50_000)).bigEndian
            bindResult = withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
            }
            if bindResult == 0 { break }
        }
        try check(bindResult == 0, "无法绑定临时监听 socket")
        try check(listen(fd, 1) == 0, "无法监听临时 socket")
        var bound = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameResult = withUnsafeMutablePointer(to: &bound) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
        }
        try check(nameResult == 0, "无法读取临时 socket 端口")
        let occupiedPort = Int(UInt16(bigEndian: bound.sin_port))
        let allocator = PortAllocator()
        try check(!allocator.isPortAvailable(occupiedPort), "占用端口被错误判定为可用")
        let allocated = try allocator.allocatePort(preferred: nil, range: occupiedPort...(occupiedPort + 10), excluding: [occupiedPort + 1])
        try check(allocated != occupiedPort, "分配到了被占用端口")
        try check(allocated != occupiedPort + 1, "分配到了排除端口")
        try check((occupiedPort...(occupiedPort + 10)).contains(allocated), "分配端口超出范围")
        allocator.releasePort(allocated)
        let reallocated = try allocator.allocatePort(preferred: allocated, range: occupiedPort...(occupiedPort + 10), excluding: [])
        try check(reallocated == allocated, "释放后的首选端口未能立即重用")
    }

    private static func testProfileStoreRoundTrip() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("HeadlessHubSelfTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ProfileStore(baseDirectoryURL: root)
        let profileA = BrowserProfile(name: "配置 A", group: "组一", enginePath: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", initialURL: "https://example.com", headless: true, dataDirMode: .ephemeral, customDataDir: nil, preferredPort: 9333, viewport: ViewportSize(width: 1024, height: 768), userAgent: "UA-A", proxyServer: "http://127.0.0.1:8080", ignoreCertificateErrors: true, disableGPU: true, extraArguments: "--lang=zh-CN", createdAt: Date(timeIntervalSince1970: 100), updatedAt: Date(timeIntervalSince1970: 101))
        let profileB = BrowserProfile(name: "配置 B", group: "组二", enginePath: nil, initialURL: "about:blank", headless: false, dataDirMode: .persistent, customDataDir: "/tmp/profile-b", preferredPort: nil, viewport: .mobile390, userAgent: nil, proxyServer: "socks5://127.0.0.1:1080", ignoreCertificateErrors: false, disableGPU: false, extraArguments: "--incognito", createdAt: Date(timeIntervalSince1970: 200), updatedAt: Date(timeIntervalSince1970: 201))
        let defaultProfile = BrowserProfile()
        try check(defaultProfile.headless == false, "默认新建实例应为桌面窗口（有头）模式")
        try check(defaultProfile.initialURL == "https://hark.com", "默认新建实例初始网址应为 https://hark.com")
        let settings = AppSettings(defaultEnginePath: profileA.enginePath, portRangeStart: 9333, portRangeEnd: 9444, dataRootDirectory: root.path, autoRefreshIntervalSeconds: 1.5, customEnginePaths: ["/tmp/custom-browser"], confirmOnQuitWithRunningInstances: true, enableGPUAcceleration: false, defaultHeadlessMode: true)
        try store.saveProfiles([profileA, profileB])
        try store.saveSettings(settings)
        let reloaded = ProfileStore(baseDirectoryURL: root)
        try check(try reloaded.loadProfiles() == [profileA, profileB], "配置列表往返后不一致")
        try check(try reloaded.loadSettings() == settings, "应用设置往返后不一致")

        // 验证缺少 enableGPUAcceleration / defaultHeadlessMode 键的旧版 settings.json 向后兼容
        let legacyJSON = """
        {
          "autoRefreshIntervalSeconds": 2.0,
          "confirmOnQuitWithRunningInstances": false,
          "customEnginePaths": [],
          "dataRootDirectory": "\(root.path)",
          "portRangeEnd": 9399,
          "portRangeStart": 9222
        }
        """
        try Data(legacyJSON.utf8).write(to: root.appendingPathComponent("settings.json"), options: .atomic)
        let legacySettings = try reloaded.loadSettings()
        try check(legacySettings.enableGPUAcceleration == true, "旧版 settings.json 解码后 enableGPUAcceleration 应默认为 true")
        try check(legacySettings.defaultHeadlessMode == false, "旧版 settings.json 解码后 defaultHeadlessMode 应默认为 false")
    }

    private static func testLaunchArgumentsBuilder() async throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("HeadlessHubArgs-\(UUID().uuidString)", isDirectory: true)
        let quotedArgs = "--lang=\"zh-CN\" --foo='bar baz'"
        let shellProfile = BrowserProfile(initialURL: "https://example.com", headless: true, extraArguments: quotedArgs)
        let shellArgs = LaunchArgumentsBuilder.buildArguments(profile: shellProfile, engineKind: .chromeHeadlessShell, port: 9222, dataDirectory: temp)
        try check(!shellArgs.contains("--headless=new") && !shellArgs.contains("--headless"), "无头专用版不应重复添加 headless 参数")
        try check(shellArgs.contains(where: { $0.hasPrefix("--remote-debugging-port=") }), "缺少远程调试端口参数")
        try check(shellArgs.contains("--remote-allow-origins=*"), "缺少远程来源参数")
        try check(!shellArgs.contains("--disable-blink-features=AutomationControlled"), "默认不应注入反自动化标记参数")
        try check(!shellArgs.contains(where: { $0.hasPrefix("--user-agent=") }), "未设置自定义 UA 时应使用浏览器原生 User-Agent")
        try check(shellArgs.contains(where: { $0.hasPrefix("--user-data-dir=") }), "缺少用户数据目录参数")
        let defaultArgs = LaunchArgumentsBuilder.buildArguments(profile: BrowserProfile(), engineKind: .googleChrome, port: 9221, dataDirectory: temp)
        try check(defaultArgs.last == "https://hark.com", "默认启动参数应以 https://hark.com 结尾")
        try check(!defaultArgs.contains("--headless=new") && !defaultArgs.contains("--headless"), "默认（有头）Chrome 不应包含 headless 参数")
        try check(!defaultArgs.contains("--disable-blink-features=AutomationControlled"), "默认 Chrome 不应注入反自动化标记参数")
        try check(!defaultArgs.contains(where: { $0.hasPrefix("--user-agent=") }), "默认 Chrome 未指定自定义 UA 时不应覆盖原生 User-Agent")
        let chromeHeadless = BrowserProfile(headless: true)
        let chromeArgs = LaunchArgumentsBuilder.buildArguments(profile: chromeHeadless, engineKind: .googleChrome, port: 9223, dataDirectory: temp)
        try check(chromeArgs.contains("--headless=new"), "图形版 Chrome 无头模式参数缺失")
        let chromeGUI = BrowserProfile(headless: false)
        let guiArgs = LaunchArgumentsBuilder.buildArguments(profile: chromeGUI, engineKind: .googleChrome, port: 9224, dataDirectory: temp)
        try check(!guiArgs.contains("--headless=new"), "非无头 Chrome 不应包含 headless 参数")
        let tokenized = LaunchArgumentsBuilder.splitExtraArguments(quotedArgs)
        try check(tokenized == ["--lang=zh-CN", "--foo=bar baz"], "带引号额外参数分词结果错误：\(tokenized)")
        let proxyProfile = BrowserProfile(userAgent: "测试 UA", proxyServer: "http://127.0.0.1:8080")
        let proxyArgs = LaunchArgumentsBuilder.buildArguments(profile: proxyProfile, engineKind: .googleChrome, port: 9225, dataDirectory: temp)
        try check(proxyArgs.contains("--proxy-server=http://127.0.0.1:8080"), "代理参数缺失")
        try check(proxyArgs.contains("--user-agent=测试 UA"), "UA 参数缺失")
        try check(LaunchArgumentsBuilder.normalizedURLString("localhost:3000") == "http://localhost:3000", "localhost URL 应补全 http://")
        try check(LaunchArgumentsBuilder.normalizedURLString("hark.com") == "https://hark.com", "普通域名应补全 https://")
        try check(shellArgs.contains("--lang=zh-CN") && shellArgs.contains("--foo=bar baz"), "分词后的额外参数未完整传递")
        for flag in LaunchArgumentsBuilder.metalGPUArguments {
            try check(chromeArgs.contains(flag), "默认开启 GPU 加速时缺少参数：\(flag)")
        }
        try check(!chromeArgs.contains("--disable-gpu"), "默认开启 GPU 加速时不应包含 --disable-gpu")
        let softwareProfile = BrowserProfile(disableGPU: true)
        let softwareArgs = LaunchArgumentsBuilder.buildArguments(profile: softwareProfile, engineKind: .googleChrome, port: 9226, dataDirectory: temp)
        try check(softwareArgs.contains("--disable-gpu"), "禁用 GPU 时应包含 --disable-gpu")
        try check(!softwareArgs.contains("--use-angle=metal") && !softwareArgs.contains("--enable-gpu-rasterization") && !softwareArgs.contains("--enable-zero-copy"), "禁用 GPU 时不应包含 Metal 硬件加速参数")
    }

    private static func testMultiHeadlessE2E() async throws {
        let detector = EngineDetector()
        let engines = await detector.detectEngines(customPaths: []).filter { $0.isAvailable && !$0.isEmbedded }
        guard let engine = engines.first else {
            throw TestFailure(message: "没有可用于端到端测试的 Chromium 引擎")
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("HeadlessHubE2E-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ProfileStore(baseDirectoryURL: root)
        let htmlA = "data:text/html,<html><head><title>HeadlessHub-Instance-A</title></head><body style='background:red;width:100vw;height:100vh'></body></html>"
        let htmlB = "data:text/html,<html><head><title>HeadlessHub-Instance-B</title></head><body style='background:blue;width:100vw;height:100vh'></body></html>"
        let profileA = BrowserProfile(name: "实例 A", initialURL: htmlA, headless: true, dataDirMode: .ephemeral)
        let profileB = BrowserProfile(name: "实例 B", initialURL: htmlB, headless: true, dataDirMode: .ephemeral)
        try store.saveProfiles([profileA, profileB])
        let settings = AppSettings(portRangeStart: 9550, portRangeEnd: 9650, dataRootDirectory: root.path)
        let cdp = CDPClient()
        let manager = BrowserProcessManager(cdpClient: cdp, portAllocator: PortAllocator(), profileStore: store)
        defer { manager.terminateAllSynchronously() }
        await manager.startAll(profiles: [profileA, profileB], engineResolver: { _ in engine }, settings: settings)
        do {
            let runtimes = await manager.allRuntimes()
            guard let runtimeA = runtimes[profileA.id], let runtimeB = runtimes[profileB.id] else { throw TestFailure(message: "未找到两个实例的运行时状态") }
            try check(runtimeA.status == .running && runtimeB.status == .running, "两个实例未同时处于运行状态")
            guard let pidA = runtimeA.pid, let pidB = runtimeB.pid, let portA = runtimeA.debugPort, let portB = runtimeB.debugPort else { throw TestFailure(message: "实例缺少 PID 或调试端口") }
            try check(pidA > 0 && pidB > 0 && pidA != pidB, "两个实例 PID 无效或重复")
            try check(portA > 0 && portB > 0 && portA != portB, "两个实例调试端口无效或重复")
            let (targetA, targetB) = try await (waitForPageTarget(client: cdp, port: portA), waitForPageTarget(client: cdp, port: portB))
            let versionA = try await cdp.fetchVersion(port: portA)
            let versionB = try await cdp.fetchVersion(port: portB)
            try check(!(versionA.browser ?? "").isEmpty && !(versionB.browser ?? "").isEmpty, "CDP 版本信息缺少 browser 字段")
            guard let wsA = targetA.webSocketDebuggerUrl.flatMap(URL.init(string:)), let wsB = targetB.webSocketDebuggerUrl.flatMap(URL.init(string:)) else { throw TestFailure(message: "页面 target 缺少 WebSocket 地址") }
            try await waitUntilTitle(cdp: cdp, wsURL: wsA, expected: "HeadlessHub-Instance-A")
            try await waitUntilTitle(cdp: cdp, wsURL: wsB, expected: "HeadlessHub-Instance-B")
            try check(try await cdp.evaluateJS(wsURL: wsA, expression: "document.title").stringValue == "HeadlessHub-Instance-A", "实例 A 初始标题不匹配")
            try check(try await cdp.evaluateJS(wsURL: wsB, expression: "document.title").stringValue == "HeadlessHub-Instance-B", "实例 B 初始标题不匹配")
            let webglScript = """
            (() => {
              const c = document.createElement('canvas');
              const gl = c.getContext('webgl') || c.getContext('experimental-webgl');
              if (!gl) return 'NO_WEBGL';
              const ext = gl.getExtension('WEBGL_debug_renderer_info');
              return ext ? String(gl.getParameter(ext.UNMASKED_RENDERER_WEBGL)) : String(gl.getParameter(gl.RENDERER));
            })()
            """
            let renderer = try await cdp.evaluateJS(wsURL: wsA, expression: webglScript).stringValue ?? ""
            print("🔎 WebGL 渲染器探测：\(renderer)")
            try check(!renderer.isEmpty && renderer != "NO_WEBGL" && renderer.contains("Metal"), "Metal GPU 硬件加速未生效，实际渲染器：\(renderer)")
            let navigatedA = "data:text/html,<title>HeadlessHub-Navigated-A</title><body>navigated</body>"
            try await cdp.navigate(wsURL: wsA, to: navigatedA)
            try await waitUntilTitle(cdp: cdp, wsURL: wsA, expected: "HeadlessHub-Navigated-A")
            let screenshotA = try await cdp.captureScreenshot(wsURL: wsA, format: "png", quality: nil)
            let screenshotB = try await cdp.captureScreenshot(wsURL: wsB, format: "png", quality: nil)
            try check(screenshotA.count > 1024 && screenshotB.count > 1024, "截图数据过小")
            try check(Array(screenshotA.prefix(4)) == [0x89, 0x50, 0x4E, 0x47] && Array(screenshotB.prefix(4)) == [0x89, 0x50, 0x4E, 0x47], "截图不是标准 PNG")
            let before = try await cdp.listTargets(port: portB).filter { $0.type == "page" }.count
            let created = try await cdp.createTarget(port: portB, url: "data:text/html,<title>HeadlessHub-Extra</title>")
            let after = try await cdp.listTargets(port: portB).filter { $0.type == "page" }.count
            try check(after > before, "创建第二个标签页后 target 数量未增加")
            try await cdp.closeTarget(port: portB, targetId: created.id)
            try await waitUntilTargetClosed(client: cdp, port: portB, targetId: created.id)
            await manager.refreshAllMetrics()
            let refreshed = await manager.allRuntimes().values
            let metrics = refreshed.compactMap(\.metrics)
            try check(!metrics.isEmpty, "未读取到任何进程指标")
            try check(metrics.allSatisfy { $0.memoryMB > 0 }, "进程内存指标必须大于 0")
            await manager.stopAll()
            for _ in 0..<25 {
                if kill(pidA, 0) != 0 && kill(pidB, 0) != 0 { break }
                try await Task.sleep(for: .milliseconds(200))
            }
            try check(kill(pidA, 0) != 0 && kill(pidB, 0) != 0, "stopAll 后仍有浏览器进程存活")
        } catch {
            await manager.stopAll()
            manager.terminateAllSynchronously()
            throw error
        }
    }

    private static func waitForPageTarget(client: CDPClient, port: Int) async throws -> CDPTarget {
        for _ in 0..<30 {
            if let target = try await client.listTargets(port: port).first(where: { $0.type == "page" && $0.webSocketDebuggerUrl != nil }) { return target }
            try await Task.sleep(for: .milliseconds(200))
        }
        throw TestFailure(message: "端口 \(port) 未出现可用 page target")
    }

    private static func waitUntilTitle(cdp: CDPClient, wsURL: URL, expected: String) async throws {
        for _ in 0..<30 {
            if try await cdp.evaluateJS(wsURL: wsURL, expression: "document.title").stringValue == expected { return }
            try await Task.sleep(for: .milliseconds(200))
        }
        throw TestFailure(message: "页面标题未更新为 \(expected)")
    }

    private static func waitUntilTargetClosed(client: CDPClient, port: Int, targetId: String) async throws {
        for _ in 0..<25 {
            let remaining = try await client.listTargets(port: port)
            if !remaining.contains(where: { $0.id == targetId }) { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw TestFailure(message: "关闭的标签页仍然存在")
    }

    private static func testSessionSnapshotAndSettingsCompat() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("HeadlessHubSessionTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ProfileStore(baseDirectoryURL: root)

        let keepID = UUID()
        let orphanID = UUID()
        let tab1 = SavedTabSnapshot(id: "tab-1", title: "示例页面", url: "https://example.com", interactionStateFile: "tab-tab-1.state")
        let inst = SuspendedInstanceSnapshot(
            profileID: keepID,
            wasRunning: true,
            isEmbedded: true,
            tabs: [tab1],
            activeTabID: "tab-1",
            previewImageFile: "preview.png",
            suspendedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        let workspace = WorkspaceSessionSnapshot(
            selectedWorkspaceKind: "instance",
            selectedProfileID: keepID,
            overviewLiveGrid: true,
            instances: [inst],
            savedAt: Date(timeIntervalSince1970: 1_700_000_010)
        )
        try store.saveWorkspaceSession(workspace)
        let loadedWorkspace = try store.loadWorkspaceSession()
        try check(loadedWorkspace == workspace, "WorkspaceSessionSnapshot 往返后不一致")

        let cookie = SavedCookieSnapshot(
            name: "sid",
            value: "abc123",
            domain: ".example.com",
            path: "/",
            expiresDate: nil,
            isSecure: true,
            isHTTPOnly: true,
            isSessionOnly: true,
            sameSitePolicy: "Lax"
        )
        try store.saveSessionCookies([cookie], for: keepID)
        let loadedCookies = store.loadSessionCookies(for: keepID)
        try check(loadedCookies == [cookie], "SavedCookieSnapshot 往返后不一致")
        let httpCookie = cookie.toHTTPCookie()
        try check(httpCookie?.name == "sid" && httpCookie?.value == "abc123" && httpCookie?.isHTTPOnly == true && httpCookie?.isSecure == true && httpCookie?.isSessionOnly == true, "SavedCookieSnapshot 转 HTTPCookie 属性丢失")

        let stateBytes = Data([0x01, 0x02, 0x03, 0x04])
        try store.saveSuspendedArtifact(stateBytes, profileID: keepID, filename: "tab-tab-1.state")
        try store.saveSuspendedArtifact(Data([0xFF]), profileID: orphanID, filename: "preview.png")
        try check(store.loadSuspendedArtifact(profileID: keepID, filename: "tab-tab-1.state") == stateBytes, "挂起状态二进制读取不一致")
        store.pruneSuspendedArtifacts(keeping: [keepID])
        try check(store.loadSuspendedArtifact(profileID: keepID, filename: "tab-tab-1.state") == stateBytes, "保留实例的挂起文件不应被清理")
        try check(store.loadSuspendedArtifact(profileID: orphanID, filename: "preview.png") == nil, "孤儿实例的挂起文件应被清理")

        let downloadDir = root.appendingPathComponent("downloads", isDirectory: true)
        let sanitized = DownloadPathHelper.uniqueDestinationURL(in: downloadDir, suggestedFilename: "../dir/hello:test.txt")
        try check(sanitized.deletingLastPathComponent().standardizedFileURL == downloadDir.standardizedFileURL, "下载路径不可越出目标目录")
        try check(sanitized.lastPathComponent == "hello_test.txt", "文件名清洗结果不符合预期：\(sanitized.lastPathComponent)")
        try Data("first".utf8).write(to: sanitized)
        let second = DownloadPathHelper.uniqueDestinationURL(in: downloadDir, suggestedFilename: "../dir/hello:test.txt")
        try check(second.lastPathComponent == "hello_test (1).txt", "重名文件去重结果不符合预期：\(second.lastPathComponent)")

        let legacyJSON = """
        {
          "autoRefreshIntervalSeconds": 3.0,
          "confirmOnQuitWithRunningInstances": false,
          "customEnginePaths": [],
          "dataRootDirectory": "\(root.path)",
          "portRangeEnd": 9399,
          "portRangeStart": 9222
        }
        """
        try Data(legacyJSON.utf8).write(to: root.appendingPathComponent("settings.json"), options: .atomic)
        let upgraded = try store.loadSettings()
        try check(upgraded.restoreSessionOnLaunch == true, "旧版配置解码后 restoreSessionOnLaunch 应默认 true")
        try check(upgraded.lazyWakeSuspendedOnLaunch == false, "旧版配置解码后 lazyWakeSuspendedOnLaunch 应默认 false")
        try check(upgraded.keepChromiumRunningOnQuit == false, "旧版配置解码后 keepChromiumRunningOnQuit 应默认 false")
        try check(upgraded.closeWindowHidesToMenuBar == true, "旧版配置解码后 closeWindowHidesToMenuBar 应默认 true")
        try check(upgraded.organizeDownloadsByInstance == false, "旧版配置解码后 organizeDownloadsByInstance 应默认 false")
        try check(upgraded.downloadDirectory == AppSettings.defaultDownloadDirectory(), "旧版配置解码后 downloadDirectory 应默认为系统下载目录")
        try check(upgraded.skin == .system, "旧版配置解码后 skin 应默认 .system")
        try check(upgraded.appearanceMode == .system, "旧版配置解码后 appearanceMode 应默认 .system")
        try check(upgraded.customSkinHex == SkinHexColor.defaultCustomHex, "旧版配置解码后 customSkinHex 应默认 \(SkinHexColor.defaultCustomHex)")
    }

    private static func testChromiumDownloadAndDetachReattach() async throws {
        let detector = EngineDetector()
        let engines = await detector.detectEngines(customPaths: []).filter { $0.isAvailable && !$0.isEmbedded }
        guard let engine = engines.first else {
            throw TestFailure(message: "没有可用于下载与重连测试的 Chromium 引擎")
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("HeadlessHubDLTest-\(UUID().uuidString)", isDirectory: true)
        let downloadDir = root.appendingPathComponent("downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: downloadDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = ProfileStore(baseDirectoryURL: root)
        let html = "data:text/html,<head><title>DownloadAndDetach</title></head><body><a id='dl' download='hello.txt' href='data:text/plain;base64,SGVsbG8gSGVhZGxlc3NIdWI='>dl</a></body>"
        let profile = BrowserProfile(name: "下载重连测试", initialURL: html, headless: true, dataDirMode: .ephemeral)
        try store.saveProfiles([profile])
        let settings = AppSettings(portRangeStart: 9660, portRangeEnd: 9750, dataRootDirectory: root.path)
        let cdp = CDPClient()
        let manager1 = BrowserProcessManager(cdpClient: cdp, portAllocator: PortAllocator(), profileStore: store)
        var manager2: BrowserProcessManager?
        defer {
            manager1.terminateAllSynchronously()
            manager2?.terminateAllSynchronously()
        }

        let runtime = try await manager1.startInstance(profile: profile, engine: engine, settings: settings)
        guard let pid = runtime.pid,
              let port = runtime.debugPort,
              let dataDir = runtime.effectiveDataDir,
              let browserWS = runtime.versionInfo?.webSocketDebuggerUrl.flatMap(URL.init(string:)) else {
            throw TestFailure(message: "启动实例缺少 PID / 端口 / browserWS")
        }

        let captureBox = DownloadCaptureBox()
        let monitor = CDPDownloadMonitor(
            profileID: profile.id,
            profileName: profile.name,
            browserWSURL: browserWS,
            downloadDirectory: downloadDir,
            onUpdate: { item in captureBox.record(item) }
        )
        try await monitor.start()

        let pageTarget = try await waitForPageTarget(client: cdp, port: port)
        guard let pageWS = pageTarget.webSocketDebuggerUrl.flatMap(URL.init(string:)) else {
            await monitor.close()
            throw TestFailure(message: "页面缺少 WebSocket 地址")
        }
        try await waitUntilTitle(cdp: cdp, wsURL: pageWS, expected: "DownloadAndDetach")
        _ = try await cdp.evaluateJS(wsURL: pageWS, expression: "document.getElementById('dl').click()")

        var completedItem: DownloadItem?
        for _ in 0..<80 {
            if let item = captureBox.completedItem() {
                completedItem = item
                break
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        await monitor.close()

        guard let completedItem, let destPath = completedItem.destinationPath else {
            throw TestFailure(message: "无头 Chromium 下载超时或未收到 completed 事件")
        }
        try check(completedItem.filename == "hello.txt", "下载文件名不正确：\(completedItem.filename)")
        let fileData = try Data(contentsOf: URL(fileURLWithPath: destPath))
        let content = String(decoding: fileData, as: UTF8.self)
        try check(content == "Hello HeadlessHub", "下载文件内容不匹配：\(content)")

        // 测试脱离后由新的管理器无感重连
        await manager1.detachAllWithoutTerminating()
        try check(kill(pid, 0) == 0, "detachAllWithoutTerminating 不应杀死浏览器进程")

        let reattachManager = BrowserProcessManager(cdpClient: cdp, portAllocator: PortAllocator(), profileStore: store)
        manager2 = reattachManager
        let reattached = try await reattachManager.reattachInstance(
            profile: profile,
            pid: pid,
            port: port,
            enginePath: engine.executablePath,
            dataDir: dataDir
        )
        try check(reattached.status == .running && reattached.pid == pid, "重连后的实例状态或 PID 不一致")
        let titleAfterReattach = try await cdp.evaluateJS(wsURL: pageWS, expression: "document.title").stringValue
        try check(titleAfterReattach == "DownloadAndDetach", "重连后页面状态不一致：\(titleAfterReattach ?? "nil")")

        await reattachManager.stopAll()
        for _ in 0..<25 {
            if kill(pid, 0) != 0 { break }
            try await Task.sleep(for: .milliseconds(200))
        }
        try check(kill(pid, 0) != 0, "stopAll 后接管的浏览器进程仍未退出")
    }

    private static func testProfileOrderingAndPersistence() async throws {
        let a = BrowserProfile(name: "A")
        let b = BrowserProfile(name: "B")
        let c = BrowserProfile(name: "C")
        let d = BrowserProfile(name: "D")
        let e = BrowserProfile(name: "E")
        let initial = [a, b, c, d, e]
        let allIDs = initial.map(\.id)

        // 全量向下移动（0 -> 3 => B, C, A, D, E）
        let moveDown = ProfileOrdering.reordering(initial, visibleIDs: allIDs, fromOffsets: IndexSet(integer: 0), toOffset: 3)
        try check(moveDown.map(\.name) == ["B", "C", "A", "D", "E"], "全量向下拖拽顺序异常：\(moveDown.map(\.name))")

        // 全量向上移动（3 -> 1 => A, D, B, C, E）
        let moveUp = ProfileOrdering.reordering(initial, visibleIDs: allIDs, fromOffsets: IndexSet(integer: 3), toOffset: 1)
        try check(moveUp.map(\.name) == ["A", "D", "B", "C", "E"], "全量向上拖拽顺序异常：\(moveUp.map(\.name))")

        // 多选拖拽（[0, 2] -> 5 => B, D, E, A, C）
        let moveMulti = ProfileOrdering.reordering(initial, visibleIDs: allIDs, fromOffsets: IndexSet([0, 2]), toOffset: 5)
        try check(moveMulti.map(\.name) == ["B", "D", "E", "A", "C"], "多选拖拽顺序异常：\(moveMulti.map(\.name))")

        // 越界与空偏移应安全回退原顺序
        let invalidMove = ProfileOrdering.reordering(initial, visibleIDs: allIDs, fromOffsets: IndexSet([99]), toOffset: 0)
        try check(invalidMove == initial, "越界拖拽应保持原列表不变")

        // 筛选子集 [A, C, E] 内把 E(index 2) 拖到首位(0)，隐藏项 B、D 保持在原槽位不动
        let filteredMove = ProfileOrdering.reordering(initial, visibleIDs: [a.id, c.id, e.id], fromOffsets: IndexSet(integer: 2), toOffset: 0)
        try check(filteredMove.map(\.name) == ["E", "B", "A", "D", "C"], "筛选态拖拽不应打乱隐藏项相对位置：\(filteredMove.map(\.name))")

        // 置顶与持久化往返校验
        let topped = ProfileOrdering.movingToTop(filteredMove, id: d.id)
        try check(topped.map(\.name) == ["D", "E", "B", "A", "C"], "移到顶部结果异常：\(topped.map(\.name))")
        try check(ProfileOrdering.movingToTop(topped, id: d.id) == topped, "已在顶部的实例置顶应保持不变")

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("HeadlessHubOrderTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ProfileStore(baseDirectoryURL: root)
        try store.saveProfiles(topped)
        let reloaded = try store.loadProfiles()
        try check(reloaded.map(\.id) == topped.map(\.id), "拖拽排序持久化读取后顺序不一致")
    }

    private static func testSidebarLayoutAndProfileBadgeFormatter() async throws {
        try check(SidebarLayoutMetrics.titlebarHeight == 34, "超薄标题栏高度应为 34pt")

        // 1. resolveDisplayState：收起态、正常夹紧与极窄自动折叠
        try check(
            SidebarLayoutMetrics.resolveDisplayState(preferredWidth: 240, isCollapsed: true, containerWidth: 1180)
                == SidebarLayoutMetrics.DisplayState(isShowingRail: true, width: 64),
            "手动收起态应显示 64pt 图标栏"
        )
        try check(
            SidebarLayoutMetrics.resolveDisplayState(preferredWidth: 100, isCollapsed: false, containerWidth: 1000)
                == SidebarLayoutMetrics.DisplayState(isShowingRail: false, width: 156),
            "展开态最小宽度应夹紧至 156pt"
        )
        try check(
            SidebarLayoutMetrics.resolveDisplayState(preferredWidth: 600, isCollapsed: false, containerWidth: 1000)
                == SidebarLayoutMetrics.DisplayState(isShowingRail: false, width: 460),
            "展开态最大宽度应夹紧至 460pt"
        )
        try check(
            SidebarLayoutMetrics.resolveDisplayState(preferredWidth: 320, isCollapsed: false, containerWidth: 460)
                == SidebarLayoutMetrics.DisplayState(isShowingRail: false, width: 240),
            "容器较窄时展开宽度应受 minDetailWidth(220) 限制"
        )
        try check(
            SidebarLayoutMetrics.resolveDisplayState(preferredWidth: 240, isCollapsed: false, containerWidth: 340)
                == SidebarLayoutMetrics.DisplayState(isShowingRail: true, width: 64),
            "窗口缩窄到 340pt 时应自动切换为图标栏"
        )
        try check(
            SidebarLayoutMetrics.resolveDisplayState(preferredWidth: 240, isCollapsed: false, containerWidth: 360)
                == SidebarLayoutMetrics.DisplayState(isShowingRail: true, width: 64),
            "窗口缩窄到 360pt 时应自动切换为图标栏"
        )
        try check(
            SidebarLayoutMetrics.resolveDisplayState(preferredWidth: 240, isCollapsed: false, containerWidth: 380)
                == SidebarLayoutMetrics.DisplayState(isShowingRail: false, width: 160),
            "窗口宽 380pt 时应保留 160pt 侧栏与 220pt 详情区"
        )

        // 2. dragUpdate：向左吸附收起、图标栏向右拖出展开、右拖夹紧
        try check(
            SidebarLayoutMetrics.dragUpdate(startWidth: 240, deltaX: -130, containerWidth: 1000)
                == SidebarLayoutMetrics.DragResult(isCollapsed: true, width: 64),
            "向左拖动超过收起阈值 116pt 时应吸附折叠为图标栏"
        )
        try check(
            SidebarLayoutMetrics.dragUpdate(startWidth: 240, deltaX: -110, containerWidth: 1000)
                == SidebarLayoutMetrics.DragResult(isCollapsed: false, width: 156),
            "未达收起阈值时应保持在最小展开宽度 156pt"
        )
        try check(
            SidebarLayoutMetrics.dragUpdate(startWidth: 64, deltaX: 40, containerWidth: 1000)
                == SidebarLayoutMetrics.DragResult(isCollapsed: true, width: 64),
            "图标栏右拖不足 116pt 时应保持折叠"
        )
        try check(
            SidebarLayoutMetrics.dragUpdate(startWidth: 64, deltaX: 60, containerWidth: 1000)
                == SidebarLayoutMetrics.DragResult(isCollapsed: false, width: 156),
            "图标栏右拖越过 116pt 时应自动展开为侧栏"
        )
        try check(
            SidebarLayoutMetrics.dragUpdate(startWidth: 240, deltaX: 300, containerWidth: 1000)
                == SidebarLayoutMetrics.DragResult(isCollapsed: false, width: 460),
            "向右过度拖动应夹紧在最大允许宽度"
        )

        // 3. ProfileBadgeFormatter：微缩字标、短标签、域名与稳定色号
        try check(ProfileBadgeFormatter.monogram(for: "rowan.hale@luapi.top") == "RH", "邮箱点分隔 monogram 异常")
        try check(ProfileBadgeFormatter.monogram(for: "hark1@luapi.top") == "H1", "字母+短数字后缀 monogram 异常")
        try check(ProfileBadgeFormatter.monogram(for: "lustone1122@gmail.com") == "LU", "长数字后缀 monogram 异常")
        try check(ProfileBadgeFormatter.monogram(for: "苹果账户") == "苹果", "中文名称 monogram 异常")
        try check(ProfileBadgeFormatter.monogram(for: "账号 10") == "账10", "空格+数字后缀 monogram 异常")
        try check(ProfileBadgeFormatter.monogram(for: "   ") == "?", "空白名称应回退问号")

        try check(ProfileBadgeFormatter.shortLabel(for: " rowan.hale@luapi.top ") == "rowan.hale", "shortLabel 截取邮箱前缀异常")
        try check(ProfileBadgeFormatter.shortLabel(for: " 苹果账户 ") == "苹果账户", "shortLabel 保留普通名称异常")
        try check(ProfileBadgeFormatter.hostLabel(for: "https://www.hark.com/chat") == "hark.com", "hostLabel 去除 www 异常")
        try check(ProfileBadgeFormatter.hostLabel(for: "about:blank") == "", "about:blank hostLabel 应为空")

        let fixedID = UUID(uuidString: "11223344-5566-7788-99AA-BBCCDDEEFF00")!
        let idx1 = ProfileBadgeFormatter.colorIndex(for: fixedID, paletteCount: 10)
        let idx2 = ProfileBadgeFormatter.colorIndex(for: fixedID, paletteCount: 10)
        try check(idx1 == idx2 && (0..<10).contains(idx1), "确定性 FNV-1a 色号计算不稳定或越界")
        try check(ProfileBadgeFormatter.colorIndex(for: fixedID, paletteCount: 0) == 0, "空色板应安全返回 0")

        // 4. ProfileOrdering.moving：前移、后移与非法回退
        let p1 = BrowserProfile(name: "P1")
        let p2 = BrowserProfile(name: "P2")
        let p3 = BrowserProfile(name: "P3")
        let p4 = BrowserProfile(name: "P4")
        let base = [p1, p2, p3, p4]

        let forward = ProfileOrdering.moving(base, draggedID: p1.id, toTargetID: p3.id)
        try check(forward.map(\.name) == ["P2", "P3", "P1", "P4"], "图标栏向后拖拽排序异常：\(forward.map(\.name))")

        let backward = ProfileOrdering.moving(base, draggedID: p4.id, toTargetID: p2.id)
        try check(backward.map(\.name) == ["P1", "P4", "P2", "P3"], "图标栏向前拖拽排序异常：\(backward.map(\.name))")

        try check(ProfileOrdering.moving(base, draggedID: p2.id, toTargetID: p2.id) == base, "同项拖拽应保持不变")
        try check(ProfileOrdering.moving(base, draggedID: UUID(), toTargetID: p2.id) == base, "未知 ID 拖拽应保持不变")
    }

    private static func testAppThemeAndSkinPersistence() async throws {
        // 1. 校验 9 套皮肤元数据、RGB 合法性与透明度规则
        try check(AppSkin.allCases.count == 9, "应提供 9 套皮肤，实际：\(AppSkin.allCases.count)")
        for skin in AppSkin.allCases {
            try check(!skin.displayName.isEmpty && !skin.subtitle.isEmpty, "皮肤 \(skin.rawValue) 标题不可为空")
            let primary = skin.accentRGB(customHex: "#FF3366")
            let secondary = skin.secondaryRGB(customHex: "#FF3366")
            for channel in [primary.r, primary.g, primary.b, secondary.r, secondary.g, secondary.b] {
                try check((0.0...1.0).contains(channel), "皮肤 \(skin.rawValue) RGB 分量越界：\(channel)")
            }
            if skin == .system {
                try check(skin.sidebarTintOpacity(isDark: false) == 0 && skin.sidebarTintOpacity(isDark: true) == 0, ".system 侧栏着染透明度应为 0")
                try check(skin.canvasTintOpacity(isDark: false) == 0 && skin.canvasTintOpacity(isDark: true) == 0, ".system 画布着染透明度应为 0")
            } else {
                try check(skin.sidebarTintOpacity(isDark: false) > 0 && skin.sidebarTintOpacity(isDark: true) > 0, "多彩皮肤 \(skin.rawValue) 侧栏透明度应大于 0")
                try check(skin.canvasTintOpacity(isDark: false) > 0 && skin.canvasTintOpacity(isDark: true) > 0, "多彩皮肤 \(skin.rawValue) 画布透明度应大于 0")
            }
        }

        // 2. Hex 颜色解析、归一化、格式化与派生副色
        guard let parsed = SkinHexColor.parseHex(" 2563eb ") else {
            throw TestFailure(message: "合法 Hex 颜色解析失败")
        }
        try check(SkinHexColor.formatHex(parsed) == "#2563EB", "Hex 格式化异常：\(SkinHexColor.formatHex(parsed))")
        try check(SkinHexColor.normalizedHex("#ff3366") == "#FF3366", "Hex 归一化异常")
        try check(SkinHexColor.parseHex("#FFF") == nil && SkinHexColor.parseHex("#GGGGGG") == nil && SkinHexColor.normalizedHex("") == nil, "非法 Hex 应返回 nil")

        let derived = SkinHexColor.deriveSecondary(from: parsed)
        try check(derived != parsed, "派生副色应与主色有所区分")

        // 3. 设置持久化往返一致性 + 损坏枚举/Hex 容错回退
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("HeadlessHubSkinTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = ProfileStore(baseDirectoryURL: root)
        var settings = AppSettings()
        settings.skin = .custom
        settings.appearanceMode = .dark
        settings.customSkinHex = "#ff3366"
        try store.saveSettings(settings)

        let reloaded = try store.loadSettings()
        try check(reloaded.skin == .custom && reloaded.appearanceMode == .dark && reloaded.customSkinHex == "#FF3366", "自定义皮肤持久化读取不一致")

        let corruptJSON = """
        {
          "autoRefreshIntervalSeconds": 3.0,
          "confirmOnQuitWithRunningInstances": false,
          "customEnginePaths": [],
          "dataRootDirectory": "\(root.path)",
          "portRangeEnd": 9399,
          "portRangeStart": 9222,
          "skin": "unknown_future_skin",
          "appearanceMode": "neon_unknown",
          "customSkinHex": "not-a-color"
        }
        """
        try Data(corruptJSON.utf8).write(to: root.appendingPathComponent("settings.json"), options: .atomic)
        let recovered = try store.loadSettings()
        try check(recovered.skin == .system && recovered.appearanceMode == .system && recovered.customSkinHex == SkinHexColor.defaultCustomHex, "未知皮肤配置应安全回退默认值")
    }

    private static func testTabNavigationAndDisplayMode() async throws {
        // 1. 主页 URL 归一化、标准化 Host 与空白页判定
        try check(TabNavigationHelper.normalizedHomeURL(for: "") == "https://hark.com", "空初始地址应回退至 https://hark.com")
        try check(TabNavigationHelper.normalizedHomeURL(for: "hark.com") == "https://hark.com", "裸域名初始地址应补全 https://")
        try check(TabNavigationHelper.normalizedHomeURL(for: "http://localhost:3000") == "http://localhost:3000", "localhost 应保留 http://")

        try check(TabNavigationHelper.normalizedHost(for: "https://www.Hark.com/chat") == "hark.com", "normalizedHost 应小写并去掉 www.")
        try check(TabNavigationHelper.normalizedHost(for: "hark.com") == "hark.com", "normalizedHost 应识别裸域名")
        try check(TabNavigationHelper.normalizedHost(for: "about:blank") == "", "about:blank 不应产生 host")

        try check(TabNavigationHelper.isBlankURL(""), "空字符串应判定为空白页")
        try check(TabNavigationHelper.isBlankURL("  about:blank  "), "about:blank 应判定为空白页")
        try check(TabNavigationHelper.isBlankURL("About:SrcDoc"), "about: 协议页应判定为空白页")
        try check(!TabNavigationHelper.isBlankURL("https://hark.com"), "正常网址不应判定为空白页")

        // 2. 离开主页判断（含子域名、同域名、易混淆后缀及瞬态空白保护）
        try check(!TabNavigationHelper.isAwayFromHome(currentURL: nil, initialURL: "hark.com"), "nil 地址不应触发离开主页")
        try check(!TabNavigationHelper.isAwayFromHome(currentURL: "about:blank", initialURL: "hark.com"), "about:blank 不应触发离开主页")
        try check(!TabNavigationHelper.isAwayFromHome(currentURL: "https://hark.com/login", initialURL: "hark.com"), "同域名路径应判定在主页内")
        try check(!TabNavigationHelper.isAwayFromHome(currentURL: "https://www.hark.com/", initialURL: "https://hark.com"), "www 前缀应判定在主页内")
        try check(!TabNavigationHelper.isAwayFromHome(currentURL: "https://app.hark.com/workspace", initialURL: "hark.com"), "子域名 app.hark.com 应判定在主页内")
        try check(TabNavigationHelper.isAwayFromHome(currentURL: "https://accounts.google.com/o/oauth2", initialURL: "hark.com"), "外域 OAuth 应判定已离开主页")
        try check(TabNavigationHelper.isAwayFromHome(currentURL: "https://evil-hark.com/", initialURL: "hark.com"), "易混淆后缀域名 evil-hark.com 必须判定已离开主页")
        try check(TabNavigationHelper.homeDisplayLabel(for: "https://www.hark.com") == "hark.com", "主页显示标签应为 hark.com")
        try check(TabNavigationHelper.homeDisplayLabel(for: "about:blank") == "主页", "无域名初始页应回退为“主页”")

        // 3. 标签栏显隐规则全组合
        try check(!TabNavigationHelper.shouldShowTabBar(isRunning: false, tabCount: 3, displayMode: .always, showsInspectorPanels: true), "未运行时不应显示标签栏")
        try check(!TabNavigationHelper.shouldShowTabBar(isRunning: true, tabCount: 1, displayMode: .autoWhenMultiple, showsInspectorPanels: false), "单页自动模式应隐藏标签栏")
        try check(TabNavigationHelper.shouldShowTabBar(isRunning: true, tabCount: 2, displayMode: .autoWhenMultiple, showsInspectorPanels: false), "多页自动模式应显示标签栏")
        try check(TabNavigationHelper.shouldShowTabBar(isRunning: true, tabCount: 1, displayMode: .always, showsInspectorPanels: false), "常显模式单页也应显示标签栏")
        try check(TabNavigationHelper.shouldShowTabBar(isRunning: true, tabCount: 1, displayMode: .autoWhenMultiple, showsInspectorPanels: true), "打开调试栏时应显示标签栏")

        // 4. 标签标题展示与占位回退
        try check(TabNavigationHelper.tabDisplayTitle(title: "  Hark Workspace  ", url: "https://hark.com") == "Hark Workspace", "正常页面标题应保留并去首尾空格")
        try check(TabNavigationHelper.tabDisplayTitle(title: "新标签页", url: "https://accounts.google.com/auth") == "accounts.google.com", "占位标题应回退为域名")
        try check(TabNavigationHelper.tabDisplayTitle(title: "空白标签页", url: "about:blank") == "新标签页", "空白页无域名应回退“新标签页”")

        // 5. AppSettings.tabBarDisplayMode 持久化往返与向后兼容
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("HeadlessHubTabSettingsTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ProfileStore(baseDirectoryURL: root)

        var settings = AppSettings()
        try check(settings.tabBarDisplayMode == .autoWhenMultiple, "默认标签栏策略应为 .autoWhenMultiple")
        settings.tabBarDisplayMode = .always
        try store.saveSettings(settings)
        let reloaded = try store.loadSettings()
        try check(reloaded.tabBarDisplayMode == .always, "tabBarDisplayMode 持久化往返后不一致")

        let legacyOrCorruptJSON = """
        {
          "autoRefreshIntervalSeconds": 3.0,
          "confirmOnQuitWithRunningInstances": false,
          "customEnginePaths": [],
          "dataRootDirectory": "\(root.path)",
          "portRangeEnd": 9399,
          "portRangeStart": 9222,
          "tabBarDisplayMode": "invalid_future_mode"
        }
        """
        try Data(legacyOrCorruptJSON.utf8).write(to: root.appendingPathComponent("settings.json"), options: .atomic)
        let recovered = try store.loadSettings()
        try check(recovered.tabBarDisplayMode == .autoWhenMultiple, "损坏的 tabBarDisplayMode 应安全回退默认值")

        let missingFieldJSON = """
        {
          "autoRefreshIntervalSeconds": 3.0,
          "confirmOnQuitWithRunningInstances": false,
          "customEnginePaths": [],
          "dataRootDirectory": "\(root.path)",
          "portRangeEnd": 9399,
          "portRangeStart": 9222
        }
        """
        try Data(missingFieldJSON.utf8).write(to: root.appendingPathComponent("settings.json"), options: .atomic)
        let legacyDecoded = try store.loadSettings()
        try check(legacyDecoded.tabBarDisplayMode == .autoWhenMultiple, "旧版 settings.json 缺少字段时应默认为 .autoWhenMultiple")
    }
}

private final class DownloadCaptureBox: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [DownloadItem] = []

    func record(_ item: DownloadItem) {
        lock.withLock { items.append(item) }
    }

    func completedItem() -> DownloadItem? {
        lock.withLock { items.last(where: { $0.status == .completed }) }
    }
}

private extension CDPEvalResult {
    var stringValue: String? {
        guard !isError, let valueJSON else { return nil }
        if let data = valueJSON.data(using: .utf8), let value = try? JSONDecoder().decode(String.self, from: data) { return value }
        return valueJSON.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
    }
}

Task {
    await HeadlessHubSelfTest.run()
    exit(0)
}
dispatchMain()
