import SwiftUI
import HeadlessHubCore

@MainActor
struct BatchCreateSheet: View {
    let viewModel: AppViewModel
    @ViewState private var count = 3
    @ViewState private var startIndex = 1
    @ViewState private var template: BrowserProfile
    @ViewState private var startImmediately = true
    @ViewState private var isCreating = false
    @ViewState private var localError: String?
    @Environment(\.dismiss) private var dismiss

    init(viewModel: AppViewModel) {
        self.viewModel = viewModel
        _template = ViewState(initialValue: BrowserProfile(
            name: "账号",
            enginePath: viewModel.settings.defaultEnginePath,
            initialURL: "https://hark.com",
            headless: viewModel.settings.defaultHeadlessMode,
            disableGPU: !viewModel.settings.enableGPUAcceleration
        ))
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "square.grid.2x2").font(.title2).foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 4) { Text("批量创建多开实例").font(.title2.bold()); Text("每个实例拥有独立的调试端口与数据目录。").font(.caption).foregroundStyle(.secondary) }
                Spacer()
            }.padding(20)
            Divider()
            Form {
                Section("数量与命名") {
                    Stepper("实例数量：\(count)", value: $count, in: 1...20)
                    TextField("名称前缀", text: $template.name)
                    Stepper("起始序号：\(startIndex)", value: $startIndex, in: 1...9999)
                    Text("预览：\(template.name) \(startIndex) 至 \(template.name) \(startIndex + count - 1)").font(.caption).foregroundStyle(.secondary)
                    TextField("分组", text: $template.group)
                }
                Section("浏览器配置") {
                    TextField("初始网址", text: $template.initialURL)
                    EnginePicker(engines: viewModel.engines, path: $template.enginePath)
                    let selectedIsEmbedded = viewModel.engine(for: template)?.isEmbedded == true
                    if !selectedIsEmbedded {
                        Picker("运行模式", selection: $template.headless) {
                            Text("桌面窗口（可见窗口）").tag(false)
                            Text("无头模式（隐藏窗口）").tag(true)
                        }
                        Toggle("启用 GPU 硬件加速（Metal）", isOn: Binding(
                            get: { !template.disableGPU },
                            set: { template.disableGPU = !$0 }
                        ))
                    }
                    Picker(selectedIsEmbedded ? "隔离存储模式" : "数据目录模式", selection: $template.dataDirMode) {
                        ForEach(DataDirMode.allCases, id: \.self) { mode in Text(mode.displayName).tag(mode) }
                    }
                    if selectedIsEmbedded {
                        Text("每个内置实例拥有完全独立的 Cookie、登录态、本地存储与代理，全部在客户端内直接打开，不会弹出外部浏览器。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ViewportPicker(viewport: $template.viewport)
                    }
                }
                Section { Toggle("创建后立即全部启动", isOn: $startImmediately) }
                if let localError { Text(localError).foregroundStyle(.red).textSelection(.enabled) }
            }.formStyle(.grouped).disabled(isCreating)
            Divider()
            HStack {
                if isCreating { ProgressView().controlSize(.small); Text("正在创建并启动实例…").font(.caption).foregroundStyle(.secondary) }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction).disabled(isCreating)
                Button("创建 \(count) 个实例") {
                    if viewModel.engine(for: template)?.isHeadlessOnly == true { template.headless = true }
                    isCreating = true
                    Task {
                        let success = await viewModel.createBatch(template: template, count: count, startIndex: startIndex, startImmediately: startImmediately)
                        isCreating = false
                        if success { dismiss() } else { localError = viewModel.errorMessage }
                    }
                }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(isCreating)
            }.padding(16)
        }.frame(width: 600, height: 650).interactiveDismissDisabled(isCreating)
    }
}
