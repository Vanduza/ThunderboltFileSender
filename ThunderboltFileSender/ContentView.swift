import SwiftUI

struct ContentView: View {
    @StateObject private var engine = TransferEngine()
    @StateObject private var history = HistoryStore()
    @StateObject private var checker = LinkChecker()

    @State private var connected = false
    @State private var config: PeerConfig?
    @State private var pingMs: Double?
    @State private var tab = 0
    @State private var rechecking = false
    @State private var linkLost = false

    var body: some View {
        ZStack {
            AppBackground()
            if connected, let config {
                mainView(config)
                    .transition(.opacity)
            } else {
                SetupView(checker: checker) { newConfig, ms in
                    engine.config = newConfig
                    withAnimation(.easeOut(duration: 0.25)) {
                        config = newConfig
                        pingMs = ms
                        connected = true
                        tab = 0
                    }
                }
                .transition(.opacity)
            }
        }
        .frame(minWidth: 880, minHeight: 620)
        .preferredColorScheme(.dark)
        .onAppear {
            engine.onFinished = { [weak history] record in
                history?.append(record)
            }
        }
        .alert("雷雳链路已断开", isPresented: $linkLost) {
            Button("重新检测") { disconnect() }
            Button("继续使用", role: .cancel) {}
        } message: {
            Text("无法 ping 通对端。请检查雷雳线连接、对端是否休眠，或 IP 是否漂移。")
        }
    }

    private func mainView(_ config: PeerConfig) -> some View {
        VStack(spacing: 0) {
            header(config)
            Divider().overlay(Palette.stroke.opacity(0.4))
            Group {
                if tab == 0 {
                    TransferView(engine: engine,
                                 peerLabel: config.userAtHost,
                                 destLabel: config.normalizedDestDir)
                } else {
                    HistoryView(store: history)
                }
            }
            .frame(maxHeight: .infinity)
        }
    }

    private func header(_ config: PeerConfig) -> some View {
        HStack(spacing: 14) {
            HStack(spacing: 10) {
                BoltBadge(size: 30)
                Text("雷雳快传")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(Palette.text)
            }
            .padding(.leading, 78)

            Spacer()

            HStack(spacing: 8) {
                Circle()
                    .fill(Palette.success)
                    .frame(width: 7, height: 7)
                    .shadow(color: Palette.success.opacity(0.8), radius: 3)
                Text(config.userAtHost)
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundStyle(Palette.text)
                if let ms = pingMs {
                    Text(String(format: "%.2f ms", ms))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(ms < 1 ? Palette.success : Palette.amber)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Capsule().fill(Palette.surface.opacity(0.85)))
            .overlay(Capsule().strokeBorder(Palette.stroke.opacity(0.5), lineWidth: 1))

            Button {
                recheck(config)
            } label: {
                if rechecking {
                    ProgressView().controlSize(.small)
                } else {
                    Label("重新检测", systemImage: "arrow.clockwise")
                }
            }
            .buttonStyle(GhostButtonStyle(tint: Palette.bolt))
            .disabled(rechecking)
            .help("快速检测链路连通性")

            Button {
                disconnect()
            } label: {
                Label("更换对端", systemImage: "rectangle.portrait.and.arrow.right")
            }
            .buttonStyle(GhostButtonStyle())
            .help("返回连接设置")

            tabPicker
                .padding(.leading, 6)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    private var tabPicker: some View {
        HStack(spacing: 2) {
            tabButton("传输任务", index: 0, badge: engine.activeTasks.count)
            tabButton("历史记录", index: 1, badge: history.records.count)
        }
        .padding(3)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Palette.bgBottom.opacity(0.7)))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Palette.stroke.opacity(0.45), lineWidth: 1))
    }

    private func tabButton(_ title: String, index: Int, badge: Int) -> some View {
        Button {
            withAnimation(.easeOut(duration: 0.15)) { tab = index }
        } label: {
            HStack(spacing: 5) {
                Text(title)
                    .font(.system(size: 12.5, weight: tab == index ? .semibold : .regular))
                if badge > 0 {
                    Text("\(badge)")
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .foregroundStyle(tab == index ? .white : Palette.textDim)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(tab == index ? Palette.boltDeep : Palette.surfaceHi))
                }
            }
            .foregroundStyle(tab == index ? Palette.text : Palette.textDim)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(tab == index ? Palette.surfaceHi : .clear)
            )
        }
        .buttonStyle(.plain)
    }

    private func recheck(_ config: PeerConfig) {
        rechecking = true
        Task {
            let ms = await checker.quickPing(config.ip)
            rechecking = false
            if let ms {
                pingMs = ms
            } else {
                linkLost = true
            }
        }
    }

    private func disconnect() {
        for task in engine.activeTasks {
            engine.cancel(id: task.id)
        }
        withAnimation(.easeOut(duration: 0.2)) {
            connected = false
        }
    }
}