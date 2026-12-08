import Foundation
import Security

struct ShellResult: Sendable {
    var code: Int32
    var out: String
    var err: String
    var timedOut: Bool
}

private nonisolated final class ShellBox: @unchecked Sendable {
    private let lock = NSLock()
    private var out = Data()
    private var err = Data()
    private var resumed = false
    private var timedOut = false

    func appendOut(_ d: Data) { lock.lock(); out.append(d); lock.unlock() }
    func appendErr(_ d: Data) { lock.lock(); err.append(d); lock.unlock() }

    func markTimedOutIfPending() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if resumed { return false }
        timedOut = true
        return true
    }

    func takeResult(code: Int32, restOut: Data, restErr: Data) -> ShellResult? {
        lock.lock(); defer { lock.unlock() }
        guard !resumed else { return nil }
        resumed = true
        out.append(restOut)
        err.append(restErr)
        return ShellResult(
            code: code,
            out: String(data: out, encoding: .utf8) ?? "",
            err: String(data: err, encoding: .utf8) ?? "",
            timedOut: timedOut)
    }
}

/// Runs a command-line tool off the main actor and captures its output.
nonisolated func runTool(
    _ path: String,
    _ args: [String],
    timeout: TimeInterval = 12,
    extraEnv: [String: String] = [:]
) async -> ShellResult {
    let box = ShellBox()

    return await withCheckedContinuation { (cont: CheckedContinuation<ShellResult, Never>) in
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        if !extraEnv.isEmpty {
            var env = ProcessInfo.processInfo.environment
            for (k, v) in extraEnv { env[k] = v }
            p.environment = env
        }
        let outPipe = Pipe()
        let errPipe = Pipe()
        p.standardOutput = outPipe
        p.standardError = errPipe
        p.standardInput = FileHandle.nullDevice

        @Sendable func finish(_ code: Int32) {
            outPipe.fileHandleForReading.readabilityHandler = nil
            errPipe.fileHandleForReading.readabilityHandler = nil
            let rest = outPipe.fileHandleForReading.readDataToEndOfFile()
            let restErr = errPipe.fileHandleForReading.readDataToEndOfFile()
            if let result = box.takeResult(code: code, restOut: rest, restErr: restErr) {
                cont.resume(returning: result)
            }
        }

        outPipe.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            box.appendOut(d)
        }
        errPipe.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            box.appendErr(d)
        }
        p.terminationHandler = { proc in finish(proc.terminationStatus) }

        do {
            try p.run()
        } catch {
            // Launch failed: close our copy of the write ends so reads hit EOF.
            outPipe.fileHandleForWriting.closeFile()
            errPipe.fileHandleForWriting.closeFile()
            box.appendErr(Data("\(error)".utf8))
            finish(-1)
            return
        }

        if timeout > 0 {
            Task.detached {
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                if box.markTimedOutIfPending() && p.isRunning {
                    p.terminate()
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    if p.isRunning { kill(p.processIdentifier, SIGKILL) }
                }
            }
        }
    }
}

/// Terminates a process and its direct children (rsync spawns ssh; expect spawns rsync).
nonisolated func killProcessTree(_ p: Process?) {
    guard let p, p.isRunning else { return }
    let pid = p.processIdentifier
    Task.detached {
        let r = await runTool("/usr/bin/pgrep", ["-P", String(pid)], timeout: 3)
        for line in r.out.split(separator: "\n") {
            if let child = Int32(line.trimmingCharacters(in: .whitespaces)) {
                kill(child, SIGTERM)
            }
        }
        p.terminate()
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        if p.isRunning { kill(pid, SIGKILL) }
    }
}

enum Keychain {
    private static let service = "com.vanduza.ThunderboltFileSender"

    static func save(password: String, account: String) {
        let data = Data(password.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = data
        SecItemAdd(add as CFDictionary, nil)
    }

    static func load(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func delete(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}