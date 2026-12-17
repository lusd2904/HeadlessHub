import SwiftUI
import AppKit
import HeadlessHubCore

@MainActor
struct DockerNodeView: View {
    @Bindable var viewModel: AppViewModel
    @ViewState private var selectedID: String?
    @ViewState private var showsBatch = false
    @ViewState private var pendingDeletion: DockerBrowserInstance?
    private let deploymentCommand = "docker compose up -d --build"

    private var selectedInstance: DockerBrowserInstance? {
        viewModel.dockerInstances.first { $0.id == selectedID }
    }

    var body: some View {
        VStack(spacing: 0) {
            nodeToolbar
            if let error = viewModel.dockerError {
                HStack(alignment: .top) {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                    Text(error).font(.callout).textSelection(.enabled)
                    Spacer()
                    Button { viewModel.dockerError = nil } label: { Image(systemName: "xmark") }.buttonStyle(.plain)
                }.padding(12).background(.orange.opacity(0.1))
            }
            Divider()
            if viewModel.dockerIsOnline {
                HSplitView {
                    instanceList.frame(minWidth: 150, idealWidth: 230, maxWidth: 340)
                    if let instance = selectedInstance {
                        DockerInstanceWorkbench(viewModel: viewModel, instance: instance)
                            .id(viewModel.dockerBaseURL + "/" + instance.id)
                            .frame(minWidth: 200, maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ContentUnavailableView("选择容器实例", systemImage: "shippingbox", description: Text("从左侧选择实例，或批量创建新的浏览器。"))
                            .frame(minWidth: 200, maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            } else {
                offlineCard
            }
        }
        .sheet(isPresented: $showsBatch) { DockerBatchCreateSheet(viewModel: viewModel) }
        .confirmationDialog("删除容器实例？", isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }), titleVisibility: .visible, presenting: pendingDeletion) { instance in
            Button("删除“\(instance.name)”", role: .destructive) { Task { await viewModel.deleteDockerInstance(instance.id) } }
            Button("取消", role: .cancel) {}
        } message: { _ in Text("运行中的浏览器会先停止。") }
        .onChange(of: viewModel.dockerInstances.map(\.id), initial: true) { _, ids in
            if !ids.contains(selectedID ?? "") { selectedID = ids.first }
        }
        .task {
            await viewModel.refreshDocker(silently: true)
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
                await viewModel.refreshDocker(silently: true)
            }
        }
    }

    private var nodeToolbar: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("节点地址", systemImage: "shippingbox")
                TextField("http://127.0.0.1:18787", text: $viewModel.dockerBaseURL)
                    .textFieldStyle(.roundedBorder).font(.system(.body, design: .monospaced))
                    .onSubmit { Task { await viewModel.refreshDocker() } }
                    .disabled(viewModel.dockerBusy)
                Button { Task { await viewModel.refreshDocker() } } label: { Label("刷新", systemImage: "arrow.clockwise") }
                    .disabled(viewModel.dockerBusy)
                Button("打开 Web 控制台", systemImage: "safari") {
                    do { NSWorkspace.shared.open(try viewModel.dockerNodeURL()) }
                    catch { viewModel.dockerError = error.localizedDescription }
                }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    Circle().fill(viewModel.dockerIsOnline ? Color.green : Color.secondary).frame(width: 8, height: 8)
                    Text(viewModel.dockerIsOnline ? "容器在线 · 运行 \(viewModel.dockerHealth?.runningCount ?? 0) / 共 \(viewModel.dockerHealth?.totalCount ?? 0)" : "容器离线")
                        .font(.caption).foregroundStyle(.secondary)
                    if let version = viewModel.dockerHealth?.chromiumVersion { Text(version).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                    if viewModel.dockerBusy { ProgressView().controlSize(.small) }
                    Button("批量多开", systemImage: "square.grid.2x2") { showsBatch = true }
                        .buttonStyle(.borderedProminent).disabled(!viewModel.dockerIsOnline || viewModel.dockerBusy)
                    Button("全部启动", systemImage: "play.circle") { Task { await viewModel.startAllDockerInstances() } }
                        .disabled(!viewModel.dockerIsOnline || viewModel.dockerBusy || viewModel.dockerInstances.isEmpty)
                    Button("全部停止", systemImage: "stop.circle") { Task { await viewModel.stopAllDockerInstances() } }
                        .disabled(!viewModel.dockerIsOnline || viewModel.dockerBusy || !viewModel.dockerInstances.contains(where: \.isActive))
                }
            }
        }.padding(14)
    }

    private var offlineCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("连接你的 Docker 浏览器节点", systemImage: "shippingbox").font(.title2.bold())
            Text("Docker 节点尚未连接。本机浏览器工作空间可以继续使用。").foregroundStyle(.secondary)
            Text("启动 Docker 后，在项目目录执行以下命令，然后重新检测。")
            Text(deploymentCommand).font(.body.monospaced()).textSelection(.enabled)
                .padding(12).frame(maxWidth: .infinity, alignment: .leading).background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            HStack {
                Button("复制部署命令", systemImage: "doc.on.doc") { viewModel.copy(deploymentCommand) }
                Button("重新检测", systemImage: "arrow.clockwise") { Task { await viewModel.refreshDocker() } }
                    .buttonStyle(.borderedProminent).disabled(viewModel.dockerBusy)
            }
        }.padding(28).frame(maxWidth: 600).background(.background, in: RoundedRectangle(cornerRadius: 14))
            .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var instanceList: some View {
        List(selection: $selectedID) {
            ForEach(viewModel.dockerInstances) { instance in
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Circle().fill(instance.isRunning ? Color.green : instance.status == "error" ? Color.red : Color.secondary).frame(width: 7, height: 7)
                        Text(instance.name).font(.headline).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    HStack {
                        Text(instance.statusLabel)
                        if let port = instance.debugPort { Text(":\(String(port))").monospaced() }
                    }.font(.caption).foregroundStyle(.secondary)
                    HStack {
                        Button(instance.isActive ? "停止" : "启动", systemImage: instance.isActive ? "stop.fill" : "play.fill") {
                            Task {
                                if instance.isActive { await viewModel.stopDockerInstance(instance.id) }
                                else { await viewModel.startDockerInstance(instance.id) }
                            }
                        }.disabled(instance.status == "starting" || instance.status == "stopping")
                        Spacer()
                        Button(role: .destructive) { pendingDeletion = instance } label: { Image(systemName: "trash") }.help("删除容器实例")
                    }.buttonStyle(.borderless).disabled(viewModel.dockerBusy)
                }.padding(.vertical, 6).tag(instance.id)
            }
            if viewModel.dockerInstances.isEmpty { Text("暂无容器实例，点击批量多开开始。").font(.callout).foregroundStyle(.secondary) }
        }.listStyle(.sidebar)
    }
}

@MainActor
private struct DockerInstanceWorkbench: View {
    let viewModel: AppViewModel
    let instance: DockerBrowserInstance
    @ViewState private var address = ""
    @ViewState private var inputText = ""
    @ViewState private var pressEnter = true
    @ViewState private var expression = "document.title"
    @ViewState private var output = "执行结果将显示在这里"
    @ViewState private var outputIsError = false
    @ViewState private var selectedPanel = 0
    @ViewState private var logEntries: [DockerLogEntry] = []
    @ViewState private var downloadFiles: [DockerDownloadFile] = []
    @FocusState private var addressFocused: Bool

    private var pageURL: String { instance.targets.first(where: { $0.type == "page" })?.url ?? instance.initialURL }

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Text(instance.name).font(.headline)
                Text(instance.statusLabel).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("复制 CDP 地址", systemImage: "link") { viewModel.copy(viewModel.dockerEndpoint(instance)) }.disabled(instance.debugPort == nil)
                Button("复制 Playwright 代码") { viewModel.copy(viewModel.dockerPlaywrightCode(instance)) }.disabled(instance.debugPort == nil)
            }
            if let error = instance.lastError { Text(error).font(.caption).foregroundStyle(.red).textSelection(.enabled) }
            if let port = instance.debugPort {
                Text("宿主机直连 CDP：http://127.0.0.1:\(String(port))").font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                TextField("输入网址并按回车", text: $address).textFieldStyle(.roundedBorder).focused($addressFocused)
                    .onSubmit { navigate() }
                Button("前往", systemImage: "arrow.right") { navigate() }
                Button("抓图", systemImage: "camera") { Task { await viewModel.captureDocker(instance.id) } }
            }.disabled(!instance.isRunning || viewModel.dockerBusy)
            TabView(selection: $selectedPanel) {
                VStack(spacing: 10) {
                    screenshotCanvas
                    HStack {
                        TextField("先点击页面输入框，再输入文本", text: $inputText).textFieldStyle(.roundedBorder).onSubmit { sendText() }
                        Toggle("回车", isOn: $pressEnter).toggleStyle(.checkbox)
                        Button("发送") { sendText() }
                        Button("仅回车") { Task { await viewModel.insertDockerText(instance.id, text: "", pressEnter: true) } }
                    }.disabled(!instance.isRunning || viewModel.dockerBusy)
                    Text("画面每 2 秒刷新，可直接点击操作。").font(.caption).foregroundStyle(.secondary)
                }.padding(10).tabItem { Label("实时画面", systemImage: "display") }.tag(0)
                consolePanel.tabItem { Label("JavaScript", systemImage: "terminal") }.tag(1)
                logsPanel.tabItem { Label("日志", systemImage: "doc.text") }.tag(2)
                downloadsPanel.tabItem { Label("下载文件", systemImage: "arrow.down.circle") }.tag(3)
            }
        }.padding(14)
        .onAppear { address = pageURL }
        .onChange(of: pageURL) { _, value in if !addressFocused { address = value } }
        .task(id: instance.isRunning) {
            guard instance.isRunning else { return }
            while !Task.isCancelled {
                if selectedPanel == 0 && !viewModel.dockerBusy { await viewModel.captureDocker(instance.id, reportErrors: false) }
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
            }
        }
        .task(id: selectedPanel) {
            if selectedPanel == 2 { await refreshLogs() }
            else if selectedPanel == 3 { await refreshDownloads() }
        }
    }

    private var screenshotCanvas: some View {
        GeometryReader { geometry in
            ZStack {
                Color(nsColor: .underPageBackgroundColor)
                if let image = viewModel.dockerScreenshots[instance.id], instance.isRunning {
                    let rect = fittedRect(imageSize: image.size, in: geometry.size)
                    Image(nsImage: image).resizable().frame(width: rect.width, height: rect.height).position(x: rect.midX, y: rect.midY)
                    Color.clear.contentShape(Rectangle()).gesture(SpatialTapGesture().onEnded { event in
                        guard !viewModel.dockerBusy, rect.contains(event.location), rect.width > 0, rect.height > 0 else { return }
                        let viewport = viewModel.dockerScreenshotViewports[instance.id] ?? instance.viewport
                        let x = min(Double(viewport.width - 1), max(0, Double((event.location.x - rect.minX) / rect.width) * Double(viewport.width)))
                        let y = min(Double(viewport.height - 1), max(0, Double((event.location.y - rect.minY) / rect.height) * Double(viewport.height)))
                        Task { await viewModel.clickDocker(instance.id, x: x, y: y) }
                    }).help("点击画面操作容器浏览器")
                } else {
                    ContentUnavailableView(instance.isRunning ? "等待页面画面" : "容器实例尚未启动", systemImage: "display", description: Text(instance.isRunning ? "等待自动刷新，或点击抓图。" : "在左侧启动实例后即可操作。"))
                }
            }.clipShape(RoundedRectangle(cornerRadius: 10))
        }.frame(minHeight: 200)
    }

    private var consolePanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextEditor(text: $expression).font(.body.monospaced()).frame(minHeight: 90, maxHeight: 160)
                .padding(6).background(.background, in: RoundedRectangle(cornerRadius: 8))
            Button("执行 JavaScript", systemImage: "play.fill") {
                let code = expression
                Task {
                    if let result = await viewModel.evaluateDocker(instance.id, expression: code) {
                        output = result.exceptionText ?? result.valueJSON ?? result.description ?? result.type ?? "undefined"
                        outputIsError = result.isError || !result.ok
                    } else {
                        output = viewModel.dockerError ?? "节点繁忙，请稍后重试。"
                        outputIsError = true
                    }
                }
            }.buttonStyle(.borderedProminent).disabled(!instance.isRunning || viewModel.dockerBusy || expression.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Divider()
            ScrollView {
                Text(output).font(.body.monospaced()).foregroundStyle(outputIsError ? Color.red : Color.primary)
                    .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }
        }.padding(12)
    }

    private var logsPanel: some View {
        VStack {
            HStack { Text("容器浏览器日志").font(.headline); Spacer(); Button("刷新日志") { Task { await refreshLogs() } } }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(logEntries.enumerated()), id: \.offset) { _, entry in
                        Text("\(entry.timestamp ?? "") [\(entry.stream)] \(entry.message)")
                            .font(.caption.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if logEntries.isEmpty { Text("暂无日志").foregroundStyle(.secondary).padding() }
                }
            }
        }.padding(12)
    }

    private var downloadsPanel: some View {
        VStack {
            HStack {
                Text("容器内已下载文件").font(.headline)
                Spacer()
                Button("刷新文件") { Task { await refreshDownloads() } }
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(downloadFiles) { file in
                        HStack(spacing: 10) {
                            Image(systemName: "doc.fill").foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(file.name).font(.callout).lineLimit(1)
                                Text(ByteCountFormatter.string(fromByteCount: max(0, file.size), countStyle: .file))
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("保存到本地") {
                                Task {
                                    await viewModel.saveDockerDownloadToLocal(instance: instance, file: file)
                                    viewModel.showsDownloadsPopover = true
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                        .padding(8)
                        .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 8))
                    }
                    if downloadFiles.isEmpty {
                        Text("容器内尚无下载文件。在容器浏览器内触发下载后点击右上角“刷新文件”，即可一键保存到本地下载目录。")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .padding()
                    }
                }
            }
        }.padding(12)
    }

    private func navigate() { let value = address; Task { await viewModel.navigateDocker(instance.id, to: value) } }
    private func sendText() {
        let text = inputText
        let enter = pressEnter
        inputText = ""
        Task { await viewModel.insertDockerText(instance.id, text: text, pressEnter: enter) }
    }
    private func refreshLogs() async { if let entries = await viewModel.dockerLogs(instance.id) { logEntries = entries } }
    private func refreshDownloads() async { if let files = await viewModel.dockerDownloads(instance.id) { downloadFiles = files } }
    private func fittedRect(imageSize: CGSize, in available: CGSize) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0 else { return .zero }
        let scale = min(available.width / imageSize.width, available.height / imageSize.height)
        let size = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
        return CGRect(x: (available.width - size.width) / 2, y: (available.height - size.height) / 2, width: size.width, height: size.height)
    }
}

@MainActor
private struct DockerBatchCreateSheet: View {
    let viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss
    @ViewState private var count = 3
    @ViewState private var namePrefix = "Docker 浏览器"
    @ViewState private var initialURL = "https://hark.com"
    @ViewState private var viewport = ViewportSize.desktop1280
    @ViewState private var startImmediately = true
    @ViewState private var isCreating = false
    @ViewState private var localError: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack { Text("批量创建 Docker 实例").font(.title2.bold()); Spacer() }.padding(20)
            Form {
                Stepper("实例数量：\(count)", value: $count, in: 1...10)
                TextField("名称前缀", text: $namePrefix)
                TextField("初始网址", text: $initialURL)
                ViewportPicker(viewport: $viewport)
                Toggle("创建后立即启动", isOn: $startImmediately)
                if let localError { Text(localError).foregroundStyle(.red).textSelection(.enabled) }
            }.formStyle(.grouped).disabled(isCreating)
            Divider()
            HStack {
                if isCreating { ProgressView().controlSize(.small) }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction).disabled(isCreating)
                Button("创建 \(count) 个实例") { create() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .disabled(isCreating || viewModel.dockerBusy || namePrefix.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }.padding(16)
        }.frame(width: 520, height: 400).interactiveDismissDisabled(isCreating)
    }

    private func create() {
        isCreating = true
        Task {
            let success = await viewModel.createDockerBatch(namePrefix: namePrefix, count: count, initialURL: initialURL, viewport: viewport, startImmediately: startImmediately)
            isCreating = false
            if success { dismiss() } else { localError = viewModel.dockerError ?? "节点繁忙，请稍后重试。" }
        }
    }
}
