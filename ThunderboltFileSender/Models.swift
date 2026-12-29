import Foundation

struct PeerConfig: Equatable {
    var ip: String = "10.0.0.2"
    var port: String = "22"
    var username: String = NSUserName()
    var destDir: String = "/Users/\(NSUserName())/Downloads"
    var receiveDir: String = "/Users/\(NSUserName())/Downloads"
    var password: String = ""
    var rememberPassword: Bool = false

    var userAtHost: String { "\(username)@\(ip)" }

    var normalizedDestDir: String { Self.normalize(destDir, username: username) }
    var normalizedReceiveDir: String { Self.normalize(receiveDir, username: NSUserName()) }

    private static func normalize(_ dir: String, username: String) -> String {
        var d = dir.trimmingCharacters(in: .whitespacesAndNewlines)
        if d.hasPrefix("~") {
            d = "/Users/\(username)" + d.dropFirst()
        }
        if !d.hasSuffix("/") { d += "/" }
        return d
    }

    var ipIsValid: Bool {
        let parts = ip.split(separator: ".")
        guard parts.count == 4 else { return false }
        return parts.allSatisfy { p in
            guard let v = Int(p), (0...255).contains(v), String(v) == p || p == "0" else { return false }
            return true
        }
    }

    var portIsValid: Bool {
        guard let p = Int(port), (1...65535).contains(p) else { return false }
        return true
    }

    var usernameIsValid: Bool {
        !username.isEmpty && !username.contains(" ") && !username.contains("@")
    }

    var destIsValid: Bool {
        let d = normalizedDestDir
        return d.hasPrefix("/") && d.count > 1
    }

    var receiveIsValid: Bool {
        let d = normalizedReceiveDir
        return d.hasPrefix("/") && d.count > 1
    }

    var isValid: Bool { ipIsValid && portIsValid && usernameIsValid && destIsValid && receiveIsValid }

    /// Escape a path for the remote shell (used when rsync lacks --protect-args).
    var remoteDestQuoted: String {
        let d = normalizedDestDir
        return "'" + d.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    func sshShellQuoted(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

enum TaskState: Equatable {
    case preparing
    case queued
    case transferring
    case completed
    case failed(String)
    case cancelled

    var isTerminal: Bool {
        switch self {
        case .completed, .failed, .cancelled: return true
        default: return false
        }
    }

    var label: String {
        switch self {
        case .preparing: return "统计大小"
        case .queued: return "排队中"
        case .transferring: return "传输中"
        case .completed: return "已完成"
        case .failed: return "失败"
        case .cancelled: return "已取消"
        }
    }
}

/// Which side created the task, relative to the machine displaying it.
enum TaskOrigin: Equatable {
    case local, remote

    var isSend: Bool { self == .local }
    var label: String { isSend ? "发送" : "接收" }
}

struct TransferTask: Identifiable, Equatable {
    var id = UUID()
    let url: URL
    let name: String
    let isDirectory: Bool
    var origin: TaskOrigin = .local
    var remotePath: String?
    var totalBytes: Int64 = -1
    var transferredBytes: Int64 = 0
    var speedBps: Double = 0
    var state: TaskState = .preparing
    var startDate: Date?
    var endDate: Date?

    init(url: URL, name: String, isDirectory: Bool) {
        self.url = url
        self.name = name
        self.isDirectory = isDirectory
    }

    /// Rebuilds a task from the host's snapshot. `flipOrigin` is used on the
    /// guest side, where the host's "local" tasks are incoming files.
    init(snapshot: TaskSnapshot, flipOrigin: Bool) {
        id = snapshot.id
        url = URL(fileURLWithPath: snapshot.name)
        name = snapshot.name
        isDirectory = snapshot.isDirectory
        let hostOrigin: TaskOrigin = snapshot.origin == "local" ? .local : .remote
        origin = flipOrigin ? (hostOrigin == .local ? .remote : .local) : hostOrigin
        totalBytes = snapshot.totalBytes
        transferredBytes = snapshot.transferredBytes
        speedBps = snapshot.speedBps
        switch snapshot.state {
        case "queued": state = .queued
        case "transferring": state = .transferring
        case "completed": state = .completed
        case "failed": state = .failed(snapshot.error ?? "传输失败")
        case "cancelled": state = .cancelled
        default: state = .preparing
        }
        startDate = snapshot.start.map(Date.init(timeIntervalSince1970:))
        endDate = snapshot.end.map(Date.init(timeIntervalSince1970:))
    }

    var progress: Double {
        guard totalBytes > 0 else { return state == .completed ? 1 : 0 }
        return min(1, Double(transferredBytes) / Double(totalBytes))
    }

    var eta: TimeInterval? {
        guard state == .transferring, speedBps > 1, totalBytes > transferredBytes else { return nil }
        return Double(totalBytes - transferredBytes) / speedBps
    }
}

struct HistoryRecord: Identifiable, Codable, Equatable {
    var id = UUID()
    var name: String
    var isDirectory: Bool
    var bytes: Int64
    var duration: TimeInterval
    var date: Date
    var peer: String
    var destination: String
    var outcome: Outcome
    var error: String?
    var direction: Direction?

    enum Direction: String, Codable {
        case send, receive

        var label: String { self == .send ? "发送" : "接收" }
    }

    enum Outcome: String, Codable {
        case success, failed, cancelled

        var label: String {
            switch self {
            case .success: return "成功"
            case .failed: return "失败"
            case .cancelled: return "已取消"
            }
        }
    }

    var avgSpeed: Double {
        duration > 0.05 ? Double(bytes) / duration : 0
    }
}

enum Fmt {
    static func bytes(_ n: Int64) -> String {
        guard n >= 0 else { return "—" }
        return ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
    }

    static func speed(_ bps: Double) -> String {
        guard bps > 0 else { return "—" }
        return ByteCountFormatter.string(fromByteCount: Int64(bps), countStyle: .file) + "/s"
    }

    static func duration(_ t: TimeInterval) -> String {
        let s = Int(t.rounded())
        if s < 60 { return "\(s) 秒" }
        if s < 3600 { return "\(s / 60) 分 \(s % 60) 秒" }
        return "\(s / 3600) 时 \((s % 3600) / 60) 分"
    }

    static func eta(_ t: TimeInterval) -> String {
        let s = Int(t.rounded())
        if s < 60 { return "剩余 \(s) 秒" }
        if s < 3600 { return "剩余 \(s / 60) 分 \(s % 60) 秒" }
        return "剩余 \(s / 3600) 时 \((s % 3600) / 60) 分"
    }

    static func date(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "MM-dd HH:mm"
        return f.string(from: d)
    }
}