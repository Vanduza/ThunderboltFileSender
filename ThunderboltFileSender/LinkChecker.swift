import Foundation
import Combine
import SwiftUI

struct GuidanceLine: Identifiable, Equatable {
    let id = UUID()
    var text: String
    var isCommand = false
}

struct CheckStep: Identifiable, Equatable {
    enum State: Equatable { case pending, running, pass, warn, fail }
    let id: String
    let title: String
    var state: State = .pending
    var detail: String = ""
    var guidance: [GuidanceLine] = []
}

@MainActor
final class LinkChecker: ObservableObject {
    @Published var steps: [CheckStep] = []
    @Published var running = false
    @Published var succeeded = false
    @Published var localBridgeIP: String?
    @Published var pingMs: Double?

    private func set(_ id: String, _ state: CheckStep.State, detail: String = "", guidance: [GuidanceLine] = []) {
        guard let i = steps.firstIndex(where: { $0.id == id }) else { return }
        steps[i].state = state
        if !detail.isEmpty { steps[i].detail = detail }
        steps[i].guidance = guidance
    }

    /// Full link diagnosis following the Thunderbolt Bridge manual.
    func run(config: PeerConfig) async -> Bool {
        running = true
        succeeded = false
        pingMs = nil
        steps = [
            CheckStep(id: "bridge", title: "本机雷雳网桥接口"),
            CheckStep(id: "ping", title: "链路连通性（ping \(config.ip)）"),
            CheckStep(id: "port", title: "对端远程登录端口（\(config.port)）"),
            CheckStep(id: "auth", title: "SSH 登录与目标目录"),
        ]

        // 1. Local bridge interface
        set("bridge", .running)
        let ifc = await runTool("/sbin/ifconfig", ["bridge0"], timeout: 5)
        if ifc.code != 0 {
            set("bridge", .fail, detail: "未找到雷雳网桥接口 bridge0", guidance: [
                GuidanceLine(text: "打开 系统设置 > 网络，确认列表中存在「雷雳网桥」。若没有，点按右下角「…」>「添加服务」创建。"),
                GuidanceLine(text: "使用雷电 3/4 或 USB4 全功能数据线（接口旁有闪电标志）直连两台 Mac。普通 USB-C 充电线不支持雷雳协议。"),
            ])
            running = false
            return false
        }
        let bridgeOut = ifc.out
        let active = bridgeOut.contains("status: active")
        if let r = bridgeOut.range(of: #"inet (\d+\.\d+\.\d+\.\d+)"#, options: .regularExpression) {
            localBridgeIP = String(bridgeOut[r]).replacingOccurrences(of: "inet ", with: "")
        }
        var bridgeMask: UInt32?
        if let r = bridgeOut.range(of: #"netmask 0x[0-9a-f]+"#, options: .regularExpression) {
            bridgeMask = UInt32(String(bridgeOut[r]).dropFirst("netmask 0x".count), radix: 16)
        }
        if let local = localBridgeIP, let mask = bridgeMask,
           let a = Self.ipv4ToInt(local), let b = Self.ipv4ToInt(config.ip),
           (a & mask) != (b & mask) {
            set("bridge", .fail, detail: "本机网桥 \(local) 与对端 \(config.ip) 不在同一网段", guidance: [
                GuidanceLine(text: "两端雷雳网桥的 IP 必须在同一网段。建议：本机 10.0.0.1，对端 10.0.0.2，子网掩码均为 255.255.255.0。"),
                GuidanceLine(text: "若刚改为手动 IP 但本机仍显示旧地址（如 169.254.x.x），说明设置未生效：在 系统设置 > 网络 中关闭再开启「雷雳网桥」，或重新插拔线缆。"),
                GuidanceLine(text: "两端都生效后，把上方「对端雷雳网桥 IP」更新为对端的新 IP 再检测。"),
            ])
            running = false
            return false
        }
        if active {
            if localBridgeIP?.hasPrefix("169.254.") == true || config.ip.hasPrefix("169.254.") {
                set("bridge", .warn, detail: "bridge0 已连接 · 本机 IP \(localBridgeIP ?? "未知")（169.254 链路本地地址）", guidance: [
                    GuidanceLine(text: "169.254.x.x 通常是 DHCP 失败后的自动分配地址，重启、休眠或插拔线缆后可能漂移，两台 Mac 甚至可能互换地址，导致之前能连的 IP 失效。"),
                    GuidanceLine(text: "建议两端改为手动固定 IP：系统设置 > 网络 > 雷雳网桥 > 详细信息 > TCP/IP，「配置 IPv4」选「手动」。本机 10.0.0.1，对端 10.0.0.2，掩码 255.255.255.0。"),
                ])
            } else {
                set("bridge", .pass, detail: "bridge0 已连接" + (localBridgeIP.map { " · 本机 IP \($0)" } ?? ""))
            }
        } else {
            set("bridge", .warn, detail: "bridge0 存在但未连接（status: inactive）", guidance: [
                GuidanceLine(text: "检查雷雳线两端是否插紧，对端 Mac 是否已开机并登录。"),
                GuidanceLine(text: "在 系统设置 > 网络 中确认「雷雳网桥」显示为已连接；必要时重新插拔线缆。"),
            ])
        }

        // 2. Ping
        set("ping", .running)
        let ping = await runTool("/sbin/ping", ["-c", "3", "-t", "4", config.ip], timeout: 8)
        var avgMs: Double?
        if let r = ping.out.range(of: #"= [\d.]+/([\d.]+)/[\d.]+/[\d.]+ ms"#, options: .regularExpression) {
            let s = String(ping.out[r])
            let parts = s.dropFirst(2).split(separator: "/")
            if parts.count >= 2 { avgMs = Double(parts[1]) }
        }
        if ping.code != 0 || avgMs == nil {
            set("ping", .fail, detail: "无法 ping 通 \(config.ip)", guidance: [
                GuidanceLine(text: "① 两端设置固定 IP（强烈建议，避免 169.254.x.x 漂移）：系统设置 > 网络 > 雷雳网桥 > 详细信息 > TCP/IP，「配置 IPv4」改为「手动」。本机 10.0.0.1，对端 10.0.0.2，子网掩码均为 255.255.255.0。"),
                GuidanceLine(text: "② 确认输入的 IP 是对端「雷雳网桥」的 IP，而不是 Wi-Fi 的 IP。在对端执行："),
                GuidanceLine(text: "ifconfig bridge0 | grep inet", isCommand: true),
                GuidanceLine(text: "③ 仍然不通时，在本机清除 ARP 缓存后重试："),
                GuidanceLine(text: "sudo arp -d \(config.ip)", isCommand: true),
                GuidanceLine(text: "④ 必须使用 IP 地址连接，严禁使用主机名（如 xxx.local）——mDNS 可能把主机名解析到 Wi-Fi 或低速 USB 网卡。"),
            ])
            running = false
            return false
        }
        pingMs = avgMs
        if let ms = avgMs, ms >= 1.0 {
            set("ping", .warn, detail: String(format: "平均延迟 %.2f ms（偏高）", ms), guidance: [
                GuidanceLine(text: "雷雳网桥延迟应 < 0.2 ms。当前流量可能走了 Wi-Fi 或低速 USB Ethernet。"),
                GuidanceLine(text: "确认两端固定 IP 都配置在「雷雳网桥」接口上，且本机没有其他接口使用同一网段。"),
            ])
        } else {
            set("ping", .pass, detail: String(format: "平均延迟 %.3f ms · 雷雳通道正常", avgMs ?? 0))
        }

        // 3. SSH port
        set("port", .running)
        let nc = await runTool("/usr/bin/nc", ["-z", "-G", "3", config.ip, config.port], timeout: 6)
        if nc.code != 0 {
            set("port", .fail, detail: "端口 \(config.port) 无法连接", guidance: [
                GuidanceLine(text: "① 最常见原因：对端未开启「远程登录」。在对端 Mac 打开 系统设置 > 通用 > 共享 > 开启「远程登录」（Remote Login）。系统更新后此开关可能被重置。"),
                GuidanceLine(text: "② 确认端口号：默认 SSH 端口为 22，除非对端手动改过。"),
                GuidanceLine(text: "③ 排除第三方安全软件（Little Snitch、LuLu、Kaspersky 等）阻断，可临时禁用后重试。"),
                GuidanceLine(text: "④ 两台 Mac 同名时极易混淆：请确认开启「远程登录」的是对端那台，而不是本机。"),
            ])
            running = false
            return false
        }
        set("port", .pass, detail: "端口 \(config.port) 开放 · 对端已开启远程登录")

        // 4. SSH auth + ensure destination directory
        set("auth", .running)
        let mkdirCmd = "mkdir -p -- \(config.sshShellQuoted(config.normalizedDestDir)) && echo TBFS_READY"
        var sshArgs = [
            "-p", config.port,
            "-o", "StrictHostKeyChecking=accept-new",
            "-o", "ConnectTimeout=6",
            "-o", "ServerAliveInterval=15",
        ]
        if config.password.isEmpty {
            sshArgs += ["-o", "BatchMode=yes"]
        } else {
            sshArgs += ["-o", "NumberOfPasswordPrompts=1"]
        }
        sshArgs += [config.userAtHost, mkdirCmd]

        let auth: ShellResult
        if config.password.isEmpty {
            auth = await runTool("/usr/bin/ssh", sshArgs, timeout: 15)
        } else {
            auth = await runExpectPassword(tool: "/usr/bin/ssh", args: sshArgs,
                                           password: config.password, timeout: 20)
        }
        let combined = auth.out + "\n" + auth.err
        if combined.contains("TBFS_READY") {
            set("auth", .pass, detail: config.password.isEmpty
                ? "SSH 密钥认证通过 · 目标目录已就绪"
                : "密码认证通过 · 目标目录已就绪")
            succeeded = true
            running = false
            return true
        }
        if combined.contains("Host key verification failed") || combined.contains("REMOTE HOST IDENTIFICATION HAS CHANGED") {
            set("auth", .fail, detail: "对端主机密钥与历史记录不符", guidance: [
                GuidanceLine(text: "该 IP 之前连接过另一台 Mac（两台同名 Mac 交替使用、地址漂移复用时常见），SSH 为防止中间人攻击会拒绝连接。"),
                GuidanceLine(text: "确认当前对端可信后，在本机终端清除该 IP 的旧主机密钥，再回到应用重新检测："),
                GuidanceLine(text: "ssh-keygen -R \(config.ip)", isCommand: true),
            ])
        } else if combined.contains("Permission denied") {
            set("auth", .fail, detail: "SSH 认证被拒绝", guidance: config.password.isEmpty ? [
                GuidanceLine(text: "对端未配置本机的 SSH 公钥。两种解决方式："),
                GuidanceLine(text: "① 在上方填写对端账户的登录密码（推荐，最简单）。"),
                GuidanceLine(text: "② 或在本机终端把公钥复制到对端（需要输入一次密码）："),
                GuidanceLine(text: "ssh-copy-id -p \(config.port) \(config.userAtHost)", isCommand: true),
            ] : [
                GuidanceLine(text: "用户名或密码不正确。请确认「对端用户名」是对端 Mac 的账户短名称（可在对端终端执行 whoami 查看），密码为该账户的登录密码。"),
                GuidanceLine(text: "whoami", isCommand: true),
            ])
        } else if combined.contains("No route to host") || combined.contains("Connection refused") {
            set("auth", .fail, detail: "连接被拒绝或中断", guidance: [
                GuidanceLine(text: "对端「远程登录」可能刚刚被关闭，或防火墙拦截。在对端检查 系统设置 > 通用 > 共享 > 远程登录。"),
            ])
        } else {
            let tail = combined.split(separator: "\n").suffix(3).joined(separator: "\n")
            set("auth", .fail, detail: "SSH 连接失败", guidance: [
                GuidanceLine(text: String(tail.prefix(400))),
                GuidanceLine(text: "确认对端用户名与目标目录填写正确，目标目录的父目录需存在且可写。"),
            ])
        }
        running = false
        return false
    }

    /// Step 5: connect to the peer app's control channel so both screens can
    /// switch to the transfer view together.
    func connectApp(config: PeerConfig) async -> PeerLink? {
        running = true
        steps.removeAll { $0.id == "app" }
        steps.append(CheckStep(id: "app", title: "对端雷雳快传应用（端口 \(PeerLink.controlPort)）"))
        set("app", .running)
        let hello = LinkHello(
            name: Host.current().localizedName ?? ProcessInfo.processInfo.hostName,
            username: NSUserName(),
            ip: localBridgeIP,
            guestDestDir: config.normalizedDestDir,
            hostReceiveDir: config.normalizedReceiveDir)
        let link = PeerLink()
        let ok = await link.connect(to: config.ip, hello: hello)
        running = false
        if ok {
            set("app", .pass, detail: "已连接对端应用 · \(link.peerName)")
            return link
        }
        link.close()
        set("app", .fail, detail: "无法连接对端应用", guidance: [
            GuidanceLine(text: "双向互传需要两台 Mac 都打开「雷雳快传」。请在对端 Mac 上打开本应用，在设置页选择「等待连接」。"),
            GuidanceLine(text: "确认对端应用正显示「等待对端连接…」，然后回到本机点按「检测链路并连接」重试。"),
            GuidanceLine(text: "若对端安装了防火墙软件（Little Snitch、LuLu 等），请允许本应用监听端口 \(PeerLink.controlPort) 的入站连接。"),
        ])
        return nil
    }

    private static func ipv4ToInt(_ s: String) -> UInt32? {
        let parts = s.split(separator: ".")
        guard parts.count == 4 else { return nil }
        var v: UInt32 = 0
        for p in parts {
            guard let b = UInt32(p), b <= 255 else { return nil }
            v = (v << 8) | b
        }
        return v
    }

    /// Quick re-check used by the header button once connected.
    func quickPing(_ ip: String) async -> Double? {
        let r = await runTool("/sbin/ping", ["-c", "2", "-t", "3", ip], timeout: 6)
        if let range = r.out.range(of: #"= [\d.]+/([\d.]+)/[\d.]+/[\d.]+ ms"#, options: .regularExpression) {
            let parts = String(r.out[range]).dropFirst(2).split(separator: "/")
            if parts.count >= 2, let ms = Double(parts[1]) {
                pingMs = ms
                return ms
            }
        }
        return nil
    }
}

/// Runs a tool through /usr/bin/expect so an SSH password can be supplied
/// without exposing it in the process argument list.
nonisolated func runExpectPassword(
    tool: String,
    args: [String],
    password: String,
    timeout: TimeInterval
) async -> ShellResult {
    let script = """
    set timeout \(Int(timeout))
    log_user 1
    spawn -noecho {*}$argv
    expect {
        -re "assword:" {
            send "$env(TBFS_PW)\\r"
            exp_continue
        }
        timeout { exit 124 }
        eof
    }
    lassign [wait] pid spawnid os_error status
    exit $status
    """
    let tmp = FileManager.default.temporaryDirectory
        .appendingPathComponent("tbfs-auth-\(UUID().uuidString).exp")
    do {
        try script.write(to: tmp, atomically: true, encoding: .utf8)
    } catch {
        return ShellResult(code: -1, out: "", err: "\(error)", timedOut: false)
    }
    defer { try? FileManager.default.removeItem(at: tmp) }
    return await runTool("/usr/bin/expect", [tmp.path] + [tool] + args,
                         timeout: timeout + 8,
                         extraEnv: ["TBFS_PW": password])
}