import Foundation
import Combine
import SwiftUI

/// Parses rsync progress output. Confined to the stdout pipe's serial queue.
private nonisolated final class ProgressParser: @unchecked Sendable {
    struct Update {
        var bytes: Int64
        var speed: Double
    }

    let overallMode: Bool          // rsync 3.x --info=progress2 reports overall bytes
    let sizes: [String: Int64]     // relative path -> size (per-file mode)
    let totalBytes: Int64
    private var buffer = Data()
    private var completedBytes: Int64 = 0
    private var currentFile: String?
    private var currentFileBytes: Int64 = 0
    private(set) var tail = ""

    init(overallMode: Bool, sizes: [String: Int64], totalBytes: Int64) {
        self.overallMode = overallMode
        self.sizes = sizes
        self.totalBytes = totalBytes
    }

    func feed(_ data: Data) -> Update? {
        buffer.append(data)
        if let s = String(data: data, encoding: .utf8) {
            tail += s
            if tail.count > 4000 { tail = String(tail.suffix(4000)) }
        }
        var latest: Update?
        while let idx = buffer.firstIndex(where: { $0 == 0x0D || $0 == 0x0A }) {
            let lineData = buffer[buffer.startIndex..<idx]
            buffer.removeSubrange(buffer.startIndex...idx)
            guard let line = String(data: lineData, encoding: .utf8) else { continue }
            if let u = parse(line: line) { latest = u }
        }
        return latest
    }

    private static let progressRE = try! NSRegularExpression(
        pattern: #"^\s*([\d,]+)\s+(\d+)%\s+([\d.]+)\s*([kKMGT]?)B/s\s+(\d+):(\d{2}):(\d{2})"#)

    private func parse(line: String) -> Update? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return nil }

        let range = NSRange(line.startIndex..., in: line)
        if let m = Self.progressRE.firstMatch(in: line, range: range) {
            func group(_ i: Int) -> String {
                guard let r = Range(m.range(at: i), in: line) else { return "" }
                return String(line[r])
            }
            let bytes = Int64(group(1).replacingOccurrences(of: ",", with: "")) ?? 0
            let rate = Double(group(3)) ?? 0
            let mult: Double
            switch group(4).uppercased() {
            case "K": mult = 1024
            case "M": mult = 1024 * 1024
            case "G": mult = 1024 * 1024 * 1024
            case "T": mult = 1024 * 1024 * 1024 * 1024
            default: mult = 1
            }
            let speed = rate * mult
            if overallMode {
                return Update(bytes: min(bytes, max(totalBytes, bytes)), speed: speed)
            }
            currentFileBytes = bytes
            let overall = min(completedBytes + bytes, max(totalBytes, completedBytes + bytes))
            return Update(bytes: overall, speed: speed)
        }

        // Non-progress line: possibly a new file name (per-file mode).
        guard !overallMode else { return nil }
        if line.hasPrefix(" ") || line.hasPrefix("\t") { return nil }
        let lower = trimmed.lowercased()
        let noise = ["sent ", "total size", "building file list", "receiving", "created directory",
                     "rsync:", "rsync error", "@error", "skipping ", "deleting ", "transfer starting",
                     "speedup is", "literal data", "matched data", "file list"]
        if noise.contains(where: { lower.hasPrefix($0) }) { return nil }
        if trimmed.contains(" bytes") || trimmed.contains("bytes/sec") { return nil }

        // A new file entry means the previous file finished.
        if let prev = currentFile, prev != trimmed {
            completedBytes += sizes[prev] ?? currentFileBytes
        }
        currentFile = trimmed
        currentFileBytes = 0
        return nil
    }
}

@MainActor
final class TransferEngine: ObservableObject {
    @Published private(set) var tasks: [TransferTask] = []
    @Published private(set) var sessionBytes: Int64 = 0

    var config: PeerConfig?
    var onFinished: ((HistoryRecord) -> Void)?
    var onTasksChanged: (() -> Void)?

    private var process: Process?
    private var runningID: UUID?
    private var cancelRequested = false
    private var rsyncPath = "/usr/bin/rsync"
    private var rsyncIsV3 = false
    private var rsyncProbed = false
    private var lastUIUpdate: [UUID: Date] = [:]
    private var sizeCache: [UUID: (total: Int64, map: [String: Int64])] = [:]

    var activeTasks: [TransferTask] { tasks.filter { !$0.state.isTerminal } }
    var finishedTasks: [TransferTask] { tasks.filter { $0.state.isTerminal } }

    // MARK: - Queue

    func enqueue(urls: [URL]) {
        guard config != nil else { return }
        for url in urls {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
            let task = TransferTask(url: url, name: url.lastPathComponent, isDirectory: isDir.boolValue)
            tasks.append(task)
            prepare(id: task.id)
        }
        onTasksChanged?()
    }

    /// Files requested by the peer app: pulled from the peer into the local
    /// receive directory. Sizes were computed on the peer side.
    func enqueueRemote(files: [RemoteFile]) {
        guard config != nil else { return }
        for file in files {
            guard !tasks.contains(where: { $0.id == file.id }) else { continue }
            var task = TransferTask(url: URL(fileURLWithPath: file.path),
                                    name: file.name,
                                    isDirectory: file.isDirectory)
            task.id = file.id
            task.origin = .remote
            task.remotePath = file.path
            task.totalBytes = file.totalBytes
            task.state = .queued
            tasks.append(task)
            sizeCache[file.id] = (file.totalBytes, file.sizeMap)
        }
        onTasksChanged?()
        startNext()
    }

    func retry(id: UUID) {
        guard let i = tasks.firstIndex(where: { $0.id == id }) else { return }
        tasks[i].state = .queued
        tasks[i].transferredBytes = 0
        tasks[i].speedBps = 0
        tasks[i].endDate = nil
        onTasksChanged?()
        startNext()
    }

    func cancel(id: UUID) {
        guard let i = tasks.firstIndex(where: { $0.id == id }) else { return }
        if tasks[i].id == runningID {
            cancelRequested = true
            killProcessTree(process)
        } else if !tasks[i].state.isTerminal {
            tasks[i].state = .cancelled
            tasks[i].endDate = Date()
            recordHistory(for: tasks[i])
            onTasksChanged?()
        }
    }

    func clearFinished() {
        tasks.removeAll { $0.state.isTerminal }
        onTasksChanged?()
    }

    func makeSnapshot() -> LinkSnapshot {
        LinkSnapshot(tasks: tasks.map(TaskSnapshot.init(task:)), sessionBytes: sessionBytes)
    }

    private func prepare(id: UUID) {
        guard let i = tasks.firstIndex(where: { $0.id == id }) else { return }
        let url = tasks[i].url
        Task {
            let sizes = await Task.detached(priority: .userInitiated) {
                Self.computeSizes(for: url)
            }.value
            guard let j = self.tasks.firstIndex(where: { $0.id == id }) else { return }
            guard self.tasks[j].state == .preparing else { return }
            self.sizeCache[id] = sizes
            self.tasks[j].totalBytes = sizes.total
            self.tasks[j].state = .queued
            self.onTasksChanged?()
            self.startNext()
        }
    }

    private func startNext() {
        guard runningID == nil, let config else { return }
        guard let i = tasks.firstIndex(where: { $0.state == .queued }) else { return }
        tasks[i].state = .transferring
        tasks[i].startDate = Date()
        runningID = tasks[i].id
        cancelRequested = false
        let task = tasks[i]
        onTasksChanged?()
        Task { await self.run(task: task, config: config) }
    }

    // MARK: - rsync

    private func probeRsync() async {
        guard !rsyncProbed else { return }
        rsyncProbed = true
        for candidate in ["/opt/homebrew/bin/rsync", "/usr/local/bin/rsync", "/usr/bin/rsync"] {
            guard FileManager.default.isExecutableFile(atPath: candidate) else { continue }
            let r = await runTool(candidate, ["--version"], timeout: 5)
            if r.code == 0 {
                rsyncPath = candidate
                rsyncIsV3 = r.out.contains("version 3") || r.out.contains("version 4")
                return
            }
        }
    }

    private func run(task: TransferTask, config: PeerConfig) async {
        await probeRsync()
        guard runningID == task.id else { return }

        let sizes: (total: Int64, map: [String: Int64])
        if let cached = sizeCache[task.id] {
            sizes = cached
        } else if task.origin == .remote {
            sizes = (max(0, task.totalBytes), [:])
        } else {
            sizes = await Task.detached(priority: .userInitiated) {
                Self.computeSizes(for: task.url)
            }.value
        }

        var args = ["-aW", "--partial"]
        args += rsyncIsV3 ? ["--info=progress2", "--protect-args"] : ["--progress"]
        var sshCmd = "ssh -p \(config.port) -o StrictHostKeyChecking=accept-new -o ConnectTimeout=8 -o ServerAliveInterval=15"
        if config.password.isEmpty { sshCmd += " -o BatchMode=yes" }
        args += ["-e", sshCmd]
        if task.origin == .remote, let remotePath = task.remotePath {
            let receiveDir = config.normalizedReceiveDir
            do {
                try FileManager.default.createDirectory(atPath: receiveDir, withIntermediateDirectories: true)
            } catch {
                finish(id: task.id, code: -1, message: "无法创建本机接收目录：\(error.localizedDescription)")
                return
            }
            let source = rsyncIsV3
                ? "\(config.userAtHost):\(remotePath)"
                : "\(config.userAtHost):\(config.sshShellQuoted(remotePath))"
            args.append(source)
            args.append(receiveDir)
        } else {
            args.append(task.url.path)
            let dest = rsyncIsV3
                ? "\(config.userAtHost):\(config.normalizedDestDir)"
                : "\(config.userAtHost):\(config.remoteDestQuoted)"
            args.append(dest)
        }

        let parser = ProgressParser(overallMode: rsyncIsV3, sizes: sizes.map, totalBytes: sizes.total)
        let errBox = ErrBox()
        let p = Process()
        let outPipe = Pipe()
        let errPipe = Pipe()
        p.standardOutput = outPipe
        p.standardError = errPipe
        p.standardInput = FileHandle.nullDevice

        if config.password.isEmpty {
            p.executableURL = URL(fileURLWithPath: rsyncPath)
            p.arguments = args
        } else {
            let script = Self.expectScript(timeout: -1)
            let tmp = FileManager.default.temporaryDirectory
                .appendingPathComponent("tbfs-xfer-\(UUID().uuidString).exp")
            do {
                try script.write(to: tmp, atomically: true, encoding: .utf8)
            } catch {
                finish(id: task.id, code: -1, message: "无法创建认证脚本：\(error.localizedDescription)")
                return
            }
            p.executableURL = URL(fileURLWithPath: "/usr/bin/expect")
            p.arguments = [tmp.path, rsyncPath] + args
            var env = ProcessInfo.processInfo.environment
            env["TBFS_PW"] = config.password
            p.environment = env
            p.terminationHandler = { _ in try? FileManager.default.removeItem(at: tmp) }
        }

        outPipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            if let update = parser.feed(d) {
                DispatchQueue.main.async {
                    self?.applyProgress(id: task.id, bytes: update.bytes, speed: update.speed)
                }
            }
        }
        errPipe.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            errBox.append(d)
        }

        let code: Int32 = await withCheckedContinuation { cont in
            let existingTermination = p.terminationHandler
            p.terminationHandler = { proc in
                existingTermination?(proc)
                outPipe.fileHandleForReading.readabilityHandler = nil
                errPipe.fileHandleForReading.readabilityHandler = nil
                cont.resume(returning: proc.terminationStatus)
            }
            do {
                try p.run()
                self.process = p
            } catch {
                cont.resume(returning: -1)
            }
        }

        let errText = errBox.text()
        let outTail = parser.tail
        if code == 0 {
            finish(id: task.id, code: 0, message: nil)
        } else {
            finish(id: task.id, code: code, message: Self.describeError(code: code, ip: config.ip, out: outTail, err: errText))
        }
    }

    private static func expectScript(timeout: Int) -> String {
        """
        set timeout \(timeout)
        log_user 1
        spawn -noecho {*}$argv
        expect {
            -re "assword:" {
                send "$env(TBFS_PW)\\r"
                exp_continue
            }
            eof
        }
        lassign [wait] pid spawnid os_error status
        exit $status
        """
    }

    private func applyProgress(id: UUID, bytes: Int64, speed: Double) {
        guard let i = tasks.firstIndex(where: { $0.id == id }),
              tasks[i].state == .transferring else { return }
        let now = Date()
        if let last = lastUIUpdate[id], now.timeIntervalSince(last) < 0.12,
           bytes < tasks[i].totalBytes {
            return
        }
        lastUIUpdate[id] = now
        tasks[i].transferredBytes = bytes
        tasks[i].speedBps = speed
        onTasksChanged?()
    }

    private func finish(id: UUID, code: Int32, message: String?) {
        process = nil
        runningID = nil
        guard let i = tasks.firstIndex(where: { $0.id == id }) else {
            startNext()
            return
        }
        tasks[i].endDate = Date()
        tasks[i].speedBps = 0
        if cancelRequested {
            tasks[i].state = .cancelled
        } else if code == 0 {
            tasks[i].state = .completed
            if tasks[i].totalBytes > 0 {
                tasks[i].transferredBytes = tasks[i].totalBytes
                sessionBytes += tasks[i].totalBytes
            }
        } else {
            tasks[i].state = .failed(message ?? "rsync 退出码 \(code)")
        }
        lastUIUpdate[id] = nil
        sizeCache[id] = nil
        recordHistory(for: tasks[i])
        onTasksChanged?()
        startNext()
    }

    private func recordHistory(for task: TransferTask) {
        guard let config else { return }
        let outcome: HistoryRecord.Outcome
        var error: String?
        switch task.state {
        case .completed: outcome = .success
        case .failed(let m): outcome = .failed; error = m
        case .cancelled: outcome = .cancelled
        default: return
        }
        let duration = task.endDate?.timeIntervalSince(task.startDate ?? task.endDate ?? Date()) ?? 0
        let record = HistoryRecord(
            name: task.name,
            isDirectory: task.isDirectory,
            bytes: task.state == .completed ? task.totalBytes : task.transferredBytes,
            duration: max(0, duration),
            date: Date(),
            peer: config.userAtHost,
            destination: task.origin == .remote ? config.normalizedReceiveDir : config.normalizedDestDir,
            outcome: outcome,
            error: error,
            direction: task.origin == .remote ? .receive : .send)
        onFinished?(record)
    }

    private static func describeError(code: Int32, ip: String, out: String, err: String) -> String {
        let all = out + "\n" + err
        if all.contains("Host key verification failed") || all.contains("REMOTE HOST IDENTIFICATION HAS CHANGED") {
            return "对端主机密钥已变化（该 IP 曾连接过其他 Mac）。在终端执行 ssh-keygen -R \(ip) 清除旧记录后重试。"
        }
        if all.contains("Permission denied") {
            return "SSH 认证失败：用户名或密码错误，或对端未配置本机公钥。可点「重新检测」修改密码。"
        }
        if all.contains("No route to host") || all.contains("Connection refused") {
            return "链路中断或对端关闭了远程登录。请检查雷雳线连接与对端「远程登录」开关后重试。"
        }
        if all.contains("Connection timed out") || all.contains("Operation timed out") {
            return "连接超时：链路可能已断开（线缆松动、对端休眠）。检查连接后重试。"
        }
        if all.contains("No such file or directory") {
            return "目标目录不存在或无写入权限。请点「重新检测」修改目标文件夹。"
        }
        if all.contains("connection unexpectedly closed") {
            return "连接意外中断。多为对端休眠、线缆松动或安全软件拦截，检查后重试。"
        }
        let tail = all.split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("sent ") && !$0.hasPrefix("total size") }
            .suffix(2)
            .joined(separator: " · ")
        return tail.isEmpty ? "rsync 退出码 \(code)" : String(tail.prefix(300))
    }

    // MARK: - Size computation

    nonisolated static func computeSizes(for url: URL) -> (total: Int64, map: [String: Int64]) {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return (0, [:]) }
        if !isDir.boolValue {
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
            return (size, [url.lastPathComponent: size])
        }
        let base = url.deletingLastPathComponent().path
        var map: [String: Int64] = [:]
        var total: Int64 = 0
        if let en = fm.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
                                  options: [], errorHandler: { _, _ in true }) {
            for case let f as URL in en {
                let vals = try? f.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
                guard vals?.isRegularFile == true else { continue }
                let size = Int64(vals?.fileSize ?? 0)
                var rel = f.path
                if rel.hasPrefix(base + "/") { rel = String(rel.dropFirst(base.count + 1)) }
                map[rel] = size
                total += size
            }
        }
        return (total, map)
    }
}

extension TransferEngine: TransferModel {}

private nonisolated final class ErrBox: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    func append(_ d: Data) {
        lock.lock(); data.append(d); lock.unlock()
    }
    func text() -> String {
        lock.lock(); defer { lock.unlock() }
        return String(data: data.suffix(8000), encoding: .utf8) ?? ""
    }
}