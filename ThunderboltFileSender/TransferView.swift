import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Shared surface for both ends of a session: the initiator's TransferEngine
/// and the waiting side's GuestSession mirror.
@MainActor
protocol TransferModel: ObservableObject {
    var tasks: [TransferTask] { get }
    var sessionBytes: Int64 { get }
    func enqueue(urls: [URL])
    func cancel(id: UUID)
    func retry(id: UUID)
    func clearFinished()
}

extension TransferModel {
    var activeTasks: [TransferTask] { tasks.filter { !$0.state.isTerminal } }
    var finishedTasks: [TransferTask] { tasks.filter { $0.state.isTerminal } }
}

struct TransferView<Model: TransferModel>: View {
    @ObservedObject var model: Model
    let sendTarget: String
    let receiveTarget: String

    @State private var dropTargeted = false
    @State private var hoveringDrop = false

    var body: some View {
        VStack(spacing: 14) {
            dropZone
            if model.tasks.isEmpty {
                emptyState
            } else {
                taskList
            }
            footer
        }
        .padding(.horizontal, 22)
        .padding(.top, 14)
        .padding(.bottom, 16)
    }

    // MARK: - Drop zone

    private var dropZone: some View {
        let compact = !model.tasks.isEmpty
        return VStack(spacing: compact ? 6 : 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(dropTargeted ? Palette.bolt.opacity(0.10)
                          : Palette.surface.opacity(hoveringDrop ? 0.9 : 0.6))
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(
                        dropTargeted ? Palette.bolt : Palette.stroke.opacity(hoveringDrop ? 0.9 : 0.55),
                        style: StrokeStyle(lineWidth: dropTargeted ? 2 : 1.5, dash: [7, 5]))
            }
            .overlay(
                VStack(spacing: compact ? 5 : 10) {
                    Image(systemName: dropTargeted ? "arrow.down.circle.fill" : "bolt.horizontal.circle.fill")
                        .font(.system(size: compact ? 24 : 38))
                        .foregroundStyle(Palette.boltGradient)
                        .symbolEffect(.bounce, value: dropTargeted)
                    Text(dropTargeted ? "松开即开始传输" : "拖拽文件或文件夹到这里，立即发送给对端")
                        .font(.system(size: compact ? 13 : 15.5, weight: .semibold))
                        .foregroundStyle(Palette.text)
                    if !compact {
                        Text("支持多选 · 文件夹与 .app 将完整传输 · 双向互传")
                            .font(.system(size: 12))
                            .foregroundStyle(Palette.textDim)
                            .lineLimit(1)
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.up.right")
                                .foregroundStyle(Palette.bolt)
                            Text("发送到 \(sendTarget)")
                                .foregroundStyle(Palette.textDim)
                            Text("·")
                                .foregroundStyle(Palette.textFaint)
                            Image(systemName: "arrow.down.left")
                                .foregroundStyle(Palette.success)
                            Text("接收保存在 \(receiveTarget)")
                                .foregroundStyle(Palette.textDim)
                        }
                        .font(.system(size: 11.5))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    }
                    HStack(spacing: 10) {
                        Button {
                            pick(files: true)
                        } label: {
                            Label("选择文件…", systemImage: "doc.badge.plus")
                        }
                        .buttonStyle(GhostButtonStyle(tint: Palette.bolt))
                        Button {
                            pick(files: false)
                        } label: {
                            Label("选择文件夹…", systemImage: "folder.badge.plus")
                        }
                        .buttonStyle(GhostButtonStyle(tint: Palette.bolt))
                    }
                    .padding(.top, compact ? 2 : 4)
                }
                .padding(.vertical, compact ? 12 : 24)
                .padding(.horizontal, 16)
            )
            .frame(height: compact ? 118 : 210)
            .animation(.easeOut(duration: 0.15), value: dropTargeted)
            .animation(.easeOut(duration: 0.15), value: hoveringDrop)
            .onHover { hoveringDrop = $0 }
            .dropDestination(for: URL.self) { urls, _ in
                guard !urls.isEmpty else { return false }
                model.enqueue(urls: urls)
                return true
            } isTargeted: { dropTargeted = $0 }
        }
    }

    private func pick(files: Bool) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = files
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.message = files ? "选择要发送给对端的文件（可多选）" : "选择要发送给对端的文件夹（可多选）"
        panel.prompt = "传输"
        panel.begin { resp in
            if resp == .OK {
                model.enqueue(urls: panel.urls)
            }
        }
    }

    // MARK: - Task list

    private var emptyState: some View {
        VStack(spacing: 10) {
            Spacer()
            Image(systemName: "externaldrive.connected.to.line.below")
                .font(.system(size: 40))
                .foregroundStyle(Palette.textFaint)
            Text("还没有传输任务")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Palette.textDim)
            Text("两端都可以拖入文件互传，全程走雷雳网桥高速通道")
                .font(.system(size: 12))
                .foregroundStyle(Palette.textFaint)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var taskList: some View {
        ScrollView {
            LazyVStack(spacing: 10) {
                ForEach(model.tasks) { task in
                    TaskRow(task: task,
                            onCancel: { model.cancel(id: task.id) },
                            onRetry: { model.retry(id: task.id) })
                }
            }
            .padding(.vertical, 2)
            .padding(.trailing, 4)
        }
        .frame(maxHeight: .infinity)
    }

    private var footer: some View {
        HStack(spacing: 14) {
            let active = model.activeTasks.count
            let done = model.tasks.filter { $0.state == .completed }.count
            Label("队列 \(active)", systemImage: "list.number")
            Label("完成 \(done)", systemImage: "checkmark.circle")
            Label("本次已传 \(Fmt.bytes(model.sessionBytes))", systemImage: "bolt.fill")
            Spacer()
            if !model.finishedTasks.isEmpty {
                Button("清除已完成") { model.clearFinished() }
                    .buttonStyle(GhostButtonStyle())
            }
        }
        .font(.system(size: 11.5))
        .foregroundStyle(Palette.textFaint)
    }
}

struct TaskRow: View {
    let task: TransferTask
    let onCancel: () -> Void
    let onRetry: () -> Void

    @State private var hovering = false

    private var stateColor: Color {
        switch task.state {
        case .completed: return Palette.success
        case .failed: return Palette.danger
        case .cancelled: return Palette.textFaint
        case .transferring: return Palette.bolt
        default: return Palette.amber
        }
    }

    var body: some View {
        Card(padding: 13) {
            VStack(spacing: 9) {
                HStack(spacing: 11) {
                    Image(systemName: task.isDirectory ? "folder.fill" : "doc.fill")
                        .font(.system(size: 20))
                        .foregroundStyle(task.isDirectory ? Palette.amberGradient : Palette.boltGradient)
                        .frame(width: 26)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(task.name)
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(Palette.text)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        HStack(spacing: 8) {
                            Text(Fmt.bytes(task.totalBytes))
                            if task.state == .transferring {
                                Text("·")
                                Text(Fmt.speed(task.speedBps))
                                    .foregroundStyle(Palette.bolt)
                                if let eta = task.eta {
                                    Text("·")
                                    Text(Fmt.eta(eta))
                                }
                            } else if task.state == .completed,
                                      let s = task.startDate, let e = task.endDate {
                                Text("·")
                                Text("用时 \(Fmt.duration(e.timeIntervalSince(s)))")
                                let d = e.timeIntervalSince(s)
                                if d > 0.05 {
                                    Text("·")
                                    Text("平均 \(Fmt.speed(Double(task.totalBytes) / d))")
                                }
                            }
                        }
                        .font(.system(size: 11.5))
                        .foregroundStyle(Palette.textDim)
                    }
                    Spacer()
                    DirectionTag(origin: task.origin)
                    StateChip(text: task.state.label, color: stateColor)
                    if case .failed = task.state {
                        Button(action: onRetry) {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .buttonStyle(GhostButtonStyle(tint: Palette.bolt))
                        .help("重试")
                    }
                    if !task.state.isTerminal {
                        Button(action: onCancel) {
                            Image(systemName: "xmark")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .buttonStyle(GhostButtonStyle(tint: hovering ? Palette.danger : Palette.textDim))
                        .help("取消")
                        .opacity(hovering || task.state == .transferring ? 1 : 0.55)
                    }
                }

                if task.state == .transferring || task.state == .completed || task.state == .queued || task.state == .preparing {
                    progressBar
                }

                if case .failed(let message) = task.state {
                    HStack(alignment: .top, spacing: 7) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(Palette.danger)
                        Text(message)
                            .font(.system(size: 11.5))
                            .foregroundStyle(Palette.danger.opacity(0.9))
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                    .padding(9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Palette.danger.opacity(0.08)))
                }
            }
        }
        .onHover { hovering = $0 }
    }

    private var progressBar: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Palette.bgBottom.opacity(0.9))
                Capsule()
                    .fill(task.state == .completed
                          ? LinearGradient(colors: [Palette.success, Palette.success.opacity(0.7)],
                                           startPoint: .leading, endPoint: .trailing)
                          : Palette.progressGradient)
                    .frame(width: max(4, geo.size.width * task.progress))
                    .shadow(color: Palette.bolt.opacity(task.state == .transferring ? 0.5 : 0), radius: 5)
                    .animation(.linear(duration: 0.15), value: task.progress)
                if task.state == .transferring {
                    Text("\(Int(task.progress * 100))%")
                        .font(.system(size: 9.5, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .padding(.leading, 8)
                }
            }
        }
        .frame(height: 12)
    }
}

struct DirectionTag: View {
    let origin: TaskOrigin

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: origin.isSend ? "arrow.up.right" : "arrow.down.left")
                .font(.system(size: 9.5, weight: .bold))
            Text(origin.label)
                .font(.system(size: 10.5, weight: .semibold))
        }
        .foregroundStyle(origin.isSend ? Palette.bolt : Palette.success)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(Capsule().fill((origin.isSend ? Palette.bolt : Palette.success).opacity(0.10)))
    }
}