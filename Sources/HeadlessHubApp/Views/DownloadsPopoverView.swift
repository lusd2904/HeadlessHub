import SwiftUI
import HeadlessHubCore

@MainActor
struct DownloadsPopoverView: View {
    @Bindable var viewModel: AppViewModel
    private let byteFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter
    }()

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("本地下载")
                        .font(.headline)
                    Text(viewModel.resolveDownloadDirectory(for: nil).path)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                Button("打开文件夹") {
                    viewModel.openDownloadsFolder()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                if viewModel.downloads.contains(where: { $0.status != .inProgress }) {
                    Button("清空已完成") {
                        viewModel.clearCompletedDownloads()
                    }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                }
            }
            .padding(14)

            Divider()

            if viewModel.downloads.isEmpty {
                ContentUnavailableView {
                    Label("暂无下载记录", systemImage: "arrow.down.circle")
                } description: {
                    Text("在内置浏览器或本地 Chromium 中下载的文件将自动保存到本地目录并显示在这里。")
                }
                .frame(height: 240)
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(viewModel.downloads) { item in
                            downloadRow(item)
                        }
                    }
                    .padding(12)
                }
                .frame(maxHeight: 360)
            }
        }
        .frame(width: 420)
    }

    private func downloadRow(_ item: DownloadItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: iconName(for: item.status))
                    .foregroundStyle(tint(for: item.status))
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.filename)
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    HStack(spacing: 6) {
                        Text(item.profileName)
                        Text("·")
                        Text(item.sourceKind.displayName)
                        Text("·")
                        Text(sizeDescription(for: item))
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }
                Spacer(minLength: 4)
                if item.status == .inProgress {
                    Button {
                        viewModel.cancelDownload(item)
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(.borderless)
                    .help("取消下载")
                } else if item.status == .completed, item.destinationPath != nil {
                    Button {
                        viewModel.revealDownload(item)
                    } label: {
                        Image(systemName: "folder")
                    }
                    .buttonStyle(.borderless)
                    .help("在 Finder 中显示")
                    Button {
                        viewModel.openDownload(item)
                    } label: {
                        Image(systemName: "arrow.up.forward.square")
                    }
                    .buttonStyle(.borderless)
                    .help("打开文件")
                }
            }

            if item.status == .inProgress {
                if let fraction = item.fractionCompleted {
                    ProgressView(value: fraction)
                        .progressViewStyle(.linear)
                } else {
                    ProgressView()
                        .progressViewStyle(.linear)
                }
            } else if item.status == .failed, let message = item.errorMessage {
                Text(message)
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .lineLimit(2)
            }
        }
        .padding(10)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
    }

    private func sizeDescription(for item: DownloadItem) -> String {
        switch item.status {
        case .inProgress:
            let received = byteFormatter.string(fromByteCount: max(0, item.receivedBytes))
            if item.totalBytes > 0 {
                let total = byteFormatter.string(fromByteCount: item.totalBytes)
                return "\(received) / \(total)"
            }
            return received
        case .completed:
            let size = max(item.receivedBytes, item.totalBytes)
            return size > 0 ? byteFormatter.string(fromByteCount: size) : "已完成"
        case .failed:
            return "失败"
        case .canceled:
            return "已取消"
        }
    }

    private func iconName(for status: DownloadStatus) -> String {
        switch status {
        case .inProgress: "arrow.down.circle.fill"
        case .completed: "checkmark.circle.fill"
        case .failed: "exclamationmark.triangle.fill"
        case .canceled: "minus.circle"
        }
    }

    private func tint(for status: DownloadStatus) -> Color {
        switch status {
        case .inProgress: .blue
        case .completed: .green
        case .failed: .red
        case .canceled: .secondary
        }
    }
}
