import SwiftUI
import AppKit

struct SetupView: View {
    @ObservedObject var checker: LinkChecker
    let onConnected: (PeerConfig, Double?) -> Void

    @State private var config = PeerConfig()
    @State private var validationHint: String?
    @State private var showSuccess = false
    @FocusState private var focusedField: String?

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                hero
                formCard
                if !checker.steps.isEmpty {
                    checkCard
                }
                bridgeHint
            }
            .frame(maxWidth: 620)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 32)
            .padding(.top, 52)
            .padding(.bottom, 32)
        }
        .scrollIndicators(.automatic)
        .onAppear(perform: restore)
    }

    private var hero: some View {
        VStack(spacing: 12) {
            BoltBadge(size: 62)
            Text("雷雳快传")
                .font(.system(size: 27, weight: .bold))
                .foregroundStyle(Palette.text)
            Text("两台 Mac 雷雳网桥直连 · 高速文件传输")
                .font(.system(size: 13.5))
                .foregroundStyle(Palette.textDim)
        }
    }

    private var formCard: some View {
        Card(padding: 22) {
            VStack(alignment: .leading, spacing: 16) {
                Text("连接对端 Mac")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Palette.text)
                Text("首次使用前填写一次对端信息，应用会自动检测链路是否畅通。")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Palette.textDim)

                HStack(alignment: .top, spacing: 12) {
                    field("对端雷雳网桥 IP", text: $config.ip, hint: "例如 10.0.0.2", focus: "ip", width: nil)
                    field("端口", text: $config.port, hint: "22", focus: "port", width: 76)
                }
                HStack(alignment: .top, spacing: 12) {
                    field("对端用户名", text: $config.username, hint: "对端账户短名称（whoami）", focus: "user", width: nil)
                }
                field("目标文件夹（对端）", text: $config.destDir, hint: "/Users/用户名/Downloads", focus: "dest", width: nil)

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("对端登录密码")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Palette.textDim)
                        Spacer()
                        Toggle(isOn: $config.rememberPassword) {
                            Text("记住密码（钥匙串）")
                                .font(.system(size: 11.5))
                                .foregroundStyle(Palette.textFaint)
                        }
                        .toggleStyle(.checkbox)
                        .tint(Palette.bolt)
                    }
                    SecureField("留空则使用 SSH 密钥认证", text: $config.password)
                        .modifier(FieldStyle(focused: focusedField == "pw"))
                        .focused($focusedField, equals: "pw")
                    Text("密码仅用于 SSH 登录，通过系统 expect 安全传入，不会出现在命令行参数中。")
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.textFaint)
                }

                if let hint = validationHint {
                    Label(hint, systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.amber)
                }

                HStack {
                    Button {
                        startCheck()
                    } label: {
                        if checker.running {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text("正在检测链路…")
                            }
                        } else {
                            Label("检测链路并连接", systemImage: "bolt.horizontal.fill")
                        }
                    }
                    .buttonStyle(PrimaryButtonStyle(enabled: !checker.running))
                    .disabled(checker.running)
                    .keyboardShortcut(.defaultAction)

                    Spacer()
                    Text("需要两台 Mac 用雷雳线直连")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Palette.textFaint)
                }
            }
        }
    }

    private func field(_ label: String, text: Binding<String>, hint: String, focus: String, width: CGFloat?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Palette.textDim)
            TextField(hint, text: text)
                .modifier(FieldStyle(focused: focusedField == focus))
                .focused($focusedField, equals: focus)
                .frame(width: width)
                .onSubmit { if focus == "dest" { startCheck() } }
        }
        .frame(maxWidth: width == nil ? .infinity : nil, alignment: .leading)
    }

    private var checkCard: some View {
        Card(padding: 18) {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(checker.steps) { step in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 10) {
                            stepIcon(step.state)
                            Text(step.title)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(Palette.text)
                            Spacer()
                            if !step.detail.isEmpty {
                                Text(step.detail)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(step.state == .fail ? Palette.danger
                                                     : step.state == .warn ? Palette.amber
                                                     : Palette.textDim)
                                    .lineLimit(2)
                            }
                        }
                        if !step.guidance.isEmpty && (step.state == .fail || step.state == .warn) {
                            guidanceBox(step.guidance)
                        }
                    }
                }
                if showSuccess {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(Palette.success)
                        Text("链路畅通，正在进入传输界面…")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Palette.success)
                    }
                    .padding(.top, 4)
                    .transition(.opacity)
                }
            }
        }
    }

    private func stepIcon(_ state: CheckStep.State) -> some View {
        Group {
            switch state {
            case .pending:
                Image(systemName: "circle")
                    .foregroundStyle(Palette.textFaint)
            case .running:
                ProgressView().controlSize(.small)
            case .pass:
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(Palette.success)
            case .warn:
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(Palette.amber)
            case .fail:
                Image(systemName: "xmark.octagon.fill")
                    .foregroundStyle(Palette.danger)
            }
        }
        .font(.system(size: 14))
        .frame(width: 18, height: 18)
    }

    private func guidanceBox(_ lines: [GuidanceLine]) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Image(systemName: "wrench.and.screwdriver.fill")
                    .font(.system(size: 11))
                Text("如何修复")
                    .font(.system(size: 11.5, weight: .semibold))
            }
            .foregroundStyle(Palette.amber)
            ForEach(lines) { line in
                if line.isCommand {
                    HStack(spacing: 8) {
                        Text(line.text)
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(Palette.bolt)
                            .textSelection(.enabled)
                        Spacer(minLength: 4)
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(line.text, forType: .string)
                        } label: {
                            Image(systemName: "doc.on.doc")
                                .font(.system(size: 10.5))
                                .foregroundStyle(Palette.textDim)
                        }
                        .buttonStyle(.plain)
                        .help("复制命令")
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Palette.bgBottom.opacity(0.8)))
                } else {
                    Text(line.text)
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.textDim)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Palette.amber.opacity(0.07))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Palette.amber.opacity(0.3), lineWidth: 1)
        )
        .padding(.leading, 28)
    }

    private var bridgeHint: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let ip = checker.localBridgeIP {
                Label("本机雷雳网桥当前 IP：\(ip)", systemImage: "network")
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(Palette.textFaint)
            }
            Text("建议两端设置固定 IP（本机 10.0.0.1 / 对端 10.0.0.2，掩码 255.255.255.0），避免休眠或重新插拔后 IP 漂移。")
                .font(.system(size: 11.5))
                .foregroundStyle(Palette.textFaint)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 6)
    }

    // MARK: - Actions

    private func restore() {
        let d = UserDefaults.standard
        if let ip = d.string(forKey: "peer.ip") { config.ip = ip }
        if let port = d.string(forKey: "peer.port") { config.port = port }
        if let user = d.string(forKey: "peer.username") { config.username = user }
        if let dest = d.string(forKey: "peer.destDir") { config.destDir = dest }
        config.rememberPassword = d.bool(forKey: "peer.rememberPassword")
        if config.rememberPassword {
            config.password = Keychain.load(account: config.userAtHost) ?? ""
        }
        Task { _ = await checker.quickPing(config.ip) }
    }

    private func startCheck() {
        validationHint = nil
        if !config.ipIsValid {
            validationHint = "请输入有效的 IPv4 地址（必须用 IP，不能用 .local 主机名）。"
            return
        }
        if !config.portIsValid {
            validationHint = "端口需为 1–65535 之间的数字，默认 22。"
            return
        }
        if !config.usernameIsValid {
            validationHint = "请填写对端账户短名称（不含空格和 @）。"
            return
        }
        if !config.destIsValid {
            validationHint = "目标文件夹需为对端上的绝对路径，例如 /Users/用户名/Downloads。"
            return
        }
        showSuccess = false
        let snapshot = config
        Task {
            let ok = await checker.run(config: snapshot)
            if ok {
                persist(snapshot)
                withAnimation { showSuccess = true }
                try? await Task.sleep(nanoseconds: 800_000_000)
                onConnected(snapshot, checker.pingMs)
            }
        }
    }

    private func persist(_ c: PeerConfig) {
        let d = UserDefaults.standard
        d.set(c.ip, forKey: "peer.ip")
        d.set(c.port, forKey: "peer.port")
        d.set(c.username, forKey: "peer.username")
        d.set(c.destDir, forKey: "peer.destDir")
        d.set(c.rememberPassword, forKey: "peer.rememberPassword")
        if c.rememberPassword && !c.password.isEmpty {
            Keychain.save(password: c.password, account: c.userAtHost)
        } else {
            Keychain.delete(account: c.userAtHost)
        }
    }
}