import SwiftUI
import AppKit
import HeadlessHubCore

@MainActor
struct LogsInfoPanelView: View {
    let viewModel: AppViewModel
    let profile: BrowserProfile
    @ViewState private var filter = "all"
    private var filteredLogs: [InstanceLogEntry] { viewModel.runtime(profile.id).logs.filter { filter == "all" || $0.stream.rawValue == filter } }
    var body: some View {
        let isEmbedded = viewModel.isEmbedded(profile)
        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if isEmbedded {
                    codeCard("运行内核", value: viewModel.engine(for: profile)?.name ?? "内置原生浏览器（WebKit）")
                    codeCard("独立隔离存储 ID", value: profile.id.uuidString)
                    codeCard("独立代理服务器", value: (profile.proxyServer?.isEmpty == false) ? (profile.proxyServer ?? "") : "直连系统网络（未配置独立代理）")
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 5) {
                            Text("隔离存储模式").font(.headline)
                            Text(profile.dataDirMode == .persistent ? "持久化隔离存储（Cookie 与本地数据按实例 ID 独立保存）" : "临时内存隔离会话（停止后自动释放）")
                                .font(.caption.monospaced())
                        }
                        Spacer()
                        Button("清空站点数据") { Task { await viewModel.clearEmbeddedData(profile.id) } }
                            .disabled(viewModel.busyIDs.contains(profile.id))
                    }.padding(12).background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 8))
                } else {
                    codeCard("CDP HTTP 端点", value: viewModel.endpoint(profile.id))
                    codeCard("WebSocket 调试地址", value: viewModel.runtime(profile.id).versionInfo?.webSocketDebuggerUrl ?? "")
                    codeCard("Playwright 接入代码", value: viewModel.endpoint(profile.id).isEmpty ? "" : viewModel.playwrightCode(profile.id))
                    codeCard("Puppeteer 接入代码", value: viewModel.endpoint(profile.id).isEmpty ? "" : viewModel.puppeteerCode(profile.id))
                    codeCard("完整启动命令", value: viewModel.runtime(profile.id).launchCommand.map(shellQuote).joined(separator: " "))
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 5) {
                            Text("实例数据目录").font(.headline)
                            Text(viewModel.runtime(profile.id).effectiveDataDir ?? "启动后显示").font(.caption.monospaced()).textSelection(.enabled)
                        }
                        Spacer()
                        Button("在 Finder 中显示") { viewModel.revealData(profile.id) }.disabled(viewModel.runtime(profile.id).effectiveDataDir == nil)
                    }.padding(12).background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 8))
                }
                Divider()
                HStack {
                    Text("实时日志").font(.headline)
                    Picker("日志级别", selection: $filter) {
                        Text("全部").tag("all")
                        Text("标准错误 stderr").tag("stderr")
                        Text("标准输出 stdout").tag("stdout")
                        Text("系统 system").tag("system")
                    }.labelsHidden().frame(width: 175)
                    Spacer()
                    Text("\(filteredLogs.count) 条").font(.caption).foregroundStyle(.secondary)
                    Button("清空日志") { Task { await viewModel.clearLogs(profile.id) } }
                }
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 6) {
                            ForEach(filteredLogs) { entry in
                                HStack(alignment: .top, spacing: 8) {
                                    Text(entry.timestamp, style: .time).foregroundStyle(.secondary)
                                    Text(entry.stream.rawValue).foregroundStyle(entry.stream == .stderr ? Color.orange : Color.secondary).frame(width: 50, alignment: .leading)
                                    Text(entry.message).frame(maxWidth: .infinity, alignment: .leading)
                                }.font(.caption.monospaced()).textSelection(.enabled).id(entry.id)
                            }
                            if filteredLogs.isEmpty { Text("暂无日志").foregroundStyle(.secondary).padding() }
                        }.padding(10)
                    }.frame(minHeight: 200, idealHeight: 260, maxHeight: 320)
                        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                        .onChange(of: filteredLogs.last?.id) { _, id in if let id { proxy.scrollTo(id, anchor: .bottom) } }
                }
            }.padding(14)
        }
    }
    private func codeCard(_ title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack { Text(title).font(.headline); Spacer(); Button("复制") { viewModel.copy(value) }.disabled(value.isEmpty) }
            Text(value.isEmpty ? "启动实例后可用" : value).font(.caption.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
        }.padding(12).background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 8))
    }
    private func shellQuote(_ argument: String) -> String { "'" + argument.replacingOccurrences(of: "'", with: "'\"'\"'") + "'" }
}
