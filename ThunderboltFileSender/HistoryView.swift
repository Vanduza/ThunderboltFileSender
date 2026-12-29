import SwiftUI

struct HistoryView: View {
    @ObservedObject var store: HistoryStore
    @State private var confirmClear = false

    var body: some View {
        VStack(spacing: 14) {
            header
            if store.records.isEmpty {
                emptyState
            } else {
                list
            }
        }
        .padding(.horizontal, 22)
        .padding(.top, 14)
        .padding(.bottom, 16)
        .confirmationDialog("确定清除全部历史记录？", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("清除全部历史", role: .destructive) {
                withAnimation { store.clearAll() }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("共 \(store.records.count) 条记录，清除后不可恢复。已传输的文件不受影响。")
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("传输历史")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Palette.text)
                Text("共 \(store.records.count) 条 · 成功传输累计 \(Fmt.bytes(store.totalBytes))")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.textDim)
            }
            Spacer()
            if !store.records.isEmpty {
                Button {
                    confirmClear = true
                } label: {
                    Label("清除历史", systemImage: "trash")
                }
                .buttonStyle(GhostButtonStyle(tint: Palette.danger))
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Spacer()
            Image(systemName: "clock.arrow.circlepath")
                .font(.system(size: 40))
                .foregroundStyle(Palette.textFaint)
            Text("暂无历史记录")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Palette.textDim)
            Text("每次传输完成后会自动记录在这里")
                .font(.system(size: 12))
                .foregroundStyle(Palette.textFaint)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var list: some View {
        ScrollView {
            LazyVStack(spacing: 9) {
                ForEach(store.records) { record in
                    HistoryRow(record: record) {
                        withAnimation { store.delete(id: record.id) }
                    }
                }
            }
            .padding(.vertical, 2)
            .padding(.trailing, 4)
        }
        .frame(maxHeight: .infinity)
    }
}

struct HistoryRow: View {
    let record: HistoryRecord
    let onDelete: () -> Void
    @State private var hovering = false

    private var outcomeColor: Color {
        switch record.outcome {
        case .success: return Palette.success
        case .failed: return Palette.danger
        case .cancelled: return Palette.textFaint
        }
    }

    var body: some View {
        Card(padding: 12) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 11) {
                    Image(systemName: record.isDirectory ? "folder.fill" : "doc.fill")
                        .font(.system(size: 17))
                        .foregroundStyle(record.isDirectory ? Palette.amberGradient : Palette.boltGradient)
                        .frame(width: 22)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(record.name)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Palette.text)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text("\(record.peer):\(record.destination)")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(Palette.textFaint)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 3) {
                        HStack(spacing: 8) {
                            Text(Fmt.bytes(record.bytes))
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(Palette.textDim)
                            if let dir = record.direction {
                                StateChip(text: dir.label, color: dir == .send ? Palette.bolt : Palette.success)
                            }
                            StateChip(text: record.outcome.label, color: outcomeColor)
                        }
                        HStack(spacing: 6) {
                            Text(Fmt.date(record.date))
                            if record.outcome == .success {
                                Text("·")
                                Text(Fmt.duration(record.duration))
                                Text("·")
                                Text(Fmt.speed(record.avgSpeed))
                                    .foregroundStyle(Palette.bolt.opacity(0.85))
                            }
                        }
                        .font(.system(size: 10.5))
                        .foregroundStyle(Palette.textFaint)
                    }
                    Button(action: onDelete) {
                        Image(systemName: "trash")
                            .font(.system(size: 11.5))
                    }
                    .buttonStyle(GhostButtonStyle(tint: Palette.danger))
                    .help("删除这条记录")
                    .opacity(hovering ? 1 : 0)
                }
                if let error = record.error {
                    Text(error)
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.danger.opacity(0.85))
                        .lineLimit(2)
                        .textSelection(.enabled)
                }
            }
        }
        .onHover { hovering = $0 }
    }
}