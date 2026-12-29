import SwiftUI

struct ContentView: View {
    @StateObject private var engine = TransferEngine()
    @StateObject private var history = HistoryStore()
    @StateObject private var checker = LinkChecker()
    @StateObject private var guest = GuestSession()

    private enum Phase { case setup, host, guest }
    @State private var phase: Phase = .setup
    @State private var config: PeerConfig?
    @State private var link: PeerLink?
    @State private var pingMs: Double?
    @State private var tab = 0
    @State private var rechecking = false
    @State private var linkLost = false

    var body: some View {
        ZStack {
            AppBackground()
            switch phase {
            case .setup:
                SetupView(checker: checker) { newConfig, ms, newLink in
                    enterHost(config: newConfig, pingMs: ms, link: newLink)
                } onGuestReady: { newLink, hello in
                    enterGuest(link: newLink, hello: hello)
                }
                .transition(.opacity)
            case .host:
                if let config {
                    hostView(config)
                        .transition(.opacity)
                }
            case .guest:
                guestView
                    .transition(.opacity)
            }
        }
        .frame(minWidth: 880, minHeight: 620)
        .preferredColorScheme(.dark)
        .onAppear {
            engine.onFinished = { [weak history] record in
                history?.append(record)
            }
            guest.onFinished = { [weak history] record in
                history?.append(record)
            }
        }
        .alert("与对端的连接已断开", isPresented: $linkLost) {
            Button("重新连接") { disconnect() }
            Button("继续使用", role: .cancel) {}
        } message: {
            Text("雷雳链路中断、对端休眠或退出了应用。请检查连接后重新建立会话。")
        }
    }

    // MARK: - Session entry

    private func enterHost(config newConfig: PeerConfig, pingMs ms: Double?, link newLink: PeerLink) {
        engine.config = newConfig
        engine.onTasksChanged = { [weak engine, weak newLink] in
            guard let engine, let newLink else { return }
            newLink.send(.snapshot(engine.makeSnapshot()))
        }
        newLink.onMessage = { [weak engine] msg in
            switch msg {
            case .sendRequest(let files): engine?.enqueueRemote(files: files)
            case .cancel(let id): engine?.cancel(id: id)
            case .retry(let id): engine?.retry(id: id)
            case .clearFinished: engine?.clearFinished()
            case .bye: linkLost = true
            default: break
            }
        }
        newLink.onLost = { linkLost = true }
        link = newLink
        newLink.send(.snapshot(engine.makeSnapshot()))
        withAnimation(.easeOut(duration: 0.25)) {
            linkLost = false
            config = newConfig
            pingMs = ms
            phase = .host
            tab = 0
        }
    }

    private func enterGuest(link newLink: PeerLink, hello: LinkHello) {
        guest.configure(link: newLink, hello: hello)
        newLink.onMessage = { [weak guest] msg in
            switch msg {
            case .snapshot(let snapshot): guest?.apply(snapshot)
            case .bye: linkLost = true
            default: break
            }
        }
        newLink.onLost = { linkLost = true }
        link = newLink
        withAnimation(.easeOut(duration: 0.25)) {
            linkLost = false
            pingMs = nil
            phase = .guest
            tab = 0
        }
    }

    // MARK: - Main views

    private func hostView(_ config: PeerConfig) -> some View {
        VStack(spacing: 0) {
            header(peerLabel: config.userAtHost, pingIP: config.ip, disconnectTitle: "更换对端")
            Divider().overlay(Palette.stroke.opacity(0.4))
            Group {
                if tab == 0 {
                    TransferView(model: engine,
                                 sendTarget: "\(config.userAtHost):\(config.normalizedDestDir)",
                                 receiveTarget: config.normalizedReceiveDir)
                } else {
                    HistoryView(store: history)
                }
            }
            .frame(maxHeight: .infinity)
        }
    }

    private var guestView: some View {
        VStack(spacing: 0) {
            header(peerLabel: guest.hostLabel, pingIP: guest.hostHello?.ip, disconnectTitle: "断开连接")
            Divider().overlay(Palette.stroke.opacity(0.4))
            Group {
                if tab == 0 {
                    TransferView(model: guest,
                                 sendTarget: guest.sendTarget,
                                 receiveTarget: guest.receiveTarget)
                } else {
                    HistoryView(store: history)
                }
            }
            .frame(maxHeight: .infinity)
        }
    }

    private func header(peerLabel: String, pingIP: String?, disconnectTitle: String) -> some View {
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
                Text(peerLabel)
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
                if let pingIP { recheck(pingIP) }
            } label: {
                if rechecking {
                    ProgressView().controlSize(.small)
                } else {
                    Label("重新检测", systemImage: "arrow.clockwise")
                }
            }
            .buttonStyle(GhostButtonStyle(tint: Palette.bolt))
            .disabled(rechecking || pingIP == nil)
            .help("快速检测链路连通性")

            Button {
                disconnect()
            } label: {
                Label(disconnectTitle, systemImage: "rectangle.portrait.and.arrow.right")
            }
            .buttonStyle(GhostButtonStyle())
            .help("断开当前会话，返回连接设置")

            tabPicker
                .padding(.leading, 6)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    private var tabPicker: some View {
        HStack(spacing: 2) {
            tabButton("传输任务", index: 0, badge: activeCount)
            tabButton("历史记录", index: 1, badge: history.records.count)
        }
        .padding(3)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Palette.bgBottom.opacity(0.7)))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Palette.stroke.opacity(0.45), lineWidth: 1))
    }

    private var activeCount: Int {
        phase == .guest ? guest.activeTasks.count : engine.activeTasks.count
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

    private func recheck(_ ip: String) {
        rechecking = true
        Task {
            let ms = await checker.quickPing(ip)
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
        engine.onTasksChanged = nil
        engine.config = nil
        link?.close()
        link = nil
        guest.reset()
        withAnimation(.easeOut(duration: 0.2)) {
            phase = .setup
        }
    }
}