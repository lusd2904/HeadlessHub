import SwiftUI

@MainActor
struct ConsolePanelView: View {
    let viewModel: AppViewModel
    let profileID: UUID
    @ViewState private var expression = "document.title"
    @ViewState private var isEvaluating = false
    private let snippets = ["document.title", "location.href", "document.links.length", "document.body.innerText.slice(0, 300)"]
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ScrollView(.horizontal) {
                HStack { ForEach(snippets, id: \.self) { snippet in Button(snippet) { expression = snippet }.font(.caption.monospaced()) } }
            }
            TextEditor(text: $expression).font(.system(.body, design: .monospaced)).frame(minHeight: 90, maxHeight: 150)
                .padding(6).background(.background, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.quaternary))
            HStack {
                Button {
                    isEvaluating = true
                    let code = expression
                    Task { await viewModel.evaluate(profileID, expression: code); isEvaluating = false }
                } label: { Label(isEvaluating ? "执行中…" : "运行 JavaScript", systemImage: "play.fill") }
                    .buttonStyle(.borderedProminent).disabled(isEvaluating || viewModel.runtime(profileID).status != .running)
                Text("在当前活跃标签页中执行").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("清空历史") { viewModel.consoleHistory[profileID] = [] }
            }
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(viewModel.consoleHistory[profileID] ?? []) { record in
                        VStack(alignment: .leading, spacing: 7) {
                            HStack { Text(record.timestamp, style: .time).font(.caption).foregroundStyle(.secondary); Spacer(); if record.isError { Text("执行错误").font(.caption).foregroundStyle(.red) } }
                            Text("> " + record.expression).foregroundStyle(.secondary)
                            Text(record.output).foregroundStyle(record.isError ? Color.red : Color.primary)
                        }.font(.system(.body, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12).background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
                    }
                    if (viewModel.consoleHistory[profileID] ?? []).isEmpty { Text("执行结果将显示在这里").foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(32) }
                }
            }
        }.padding(14)
    }
}
