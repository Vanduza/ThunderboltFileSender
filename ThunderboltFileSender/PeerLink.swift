import Foundation
import Combine
import Network

// MARK: - Wire protocol (newline-delimited JSON over TCP)

struct LinkHello: Codable, Equatable {
    var magic = "TBFS-1"
    var name: String
    var username: String
    var ip: String?
    var guestDestDir: String?
    var hostReceiveDir: String?
}

struct RemoteFile: Codable, Equatable {
    var id: UUID
    var path: String
    var name: String
    var isDirectory: Bool
    var totalBytes: Int64
    var sizeMap: [String: Int64]
}

struct TaskSnapshot: Codable, Equatable {
    var id: UUID
    var name: String
    var isDirectory: Bool
    var origin: String
    var totalBytes: Int64
    var transferredBytes: Int64
    var speedBps: Double
    var state: String
    var error: String?
    var start: Double?
    var end: Double?
}

extension TaskSnapshot {
    init(task: TransferTask) {
        id = task.id
        name = task.name
        isDirectory = task.isDirectory
        origin = task.origin == .local ? "local" : "remote"
        totalBytes = task.totalBytes
        transferredBytes = task.transferredBytes
        speedBps = task.speedBps
        switch task.state {
        case .preparing: state = "preparing"; error = nil
        case .queued: state = "queued"; error = nil
        case .transferring: state = "transferring"; error = nil
        case .completed: state = "completed"; error = nil
        case .failed(let m): state = "failed"; error = m
        case .cancelled: state = "cancelled"; error = nil
        }
        start = task.startDate?.timeIntervalSince1970
        end = task.endDate?.timeIntervalSince1970
    }
}

struct LinkSnapshot: Codable, Equatable {
    var tasks: [TaskSnapshot]
    var sessionBytes: Int64
}

enum LinkMessage: Codable {
    case hello(LinkHello)
    case snapshot(LinkSnapshot)
    case sendRequest([RemoteFile])
    case cancel(UUID)
    case retry(UUID)
    case clearFinished
    case beat
    case bye
}

// MARK: - Control channel

@MainActor
final class PeerLink: ObservableObject {
    nonisolated static let controlPort: UInt16 = 52625

    @Published private(set) var peerHello: LinkHello?
    var onMessage: ((LinkMessage) -> Void)?
    var onAccepted: ((LinkHello) -> Void)?
    var onLost: (() -> Void)?

    private var connection: NWConnection?
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "tbfs.peerlink")
    private var rx = Data()
    private var localHello: LinkHello?
    private var established = false
    private var closedByUser = false
    private var heartbeat: Timer?
    private var lastRx = Date()
    private var connectCont: CheckedContinuation<Bool, Never>?
    private var listenCont: CheckedContinuation<Bool, Never>?

    var peerName: String { peerHello?.name ?? "对端" }

    // MARK: Initiator

    /// Connects, exchanges hellos and resolves once the peer app answered.
    func connect(to ip: String, port: UInt16 = PeerLink.controlPort, hello: LinkHello) async -> Bool {
        close()
        closedByUser = false
        localHello = hello
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { return false }
        let conn = NWConnection(host: NWEndpoint.Host(ip), port: nwPort, using: .tcp)
        connection = conn
        attach(conn)
        conn.start(queue: queue)
        let ok = await withCheckedContinuation { cont in
            connectCont = cont
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 8_000_000_000)
                guard let self, let c = self.connectCont else { return }
                self.connectCont = nil
                if !self.established {
                    self.connection?.cancel()
                    self.connection = nil
                }
                c.resume(returning: self.established)
            }
        }
        if ok { startHeartbeat() }
        return ok
    }

    // MARK: Listener

    /// Binds the control port, retrying briefly while a previous listener's
    /// socket is still being released. Resolves once the port is listening.
    func listen(hello: LinkHello) async -> Bool {
        close()
        closedByUser = false
        localHello = hello
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        for attempt in 0..<8 {
            guard let l = try? NWListener(using: params, on: NWEndpoint.Port(rawValue: Self.controlPort)!) else {
                return false
            }
            listener = l
            l.newConnectionHandler = { [weak self] conn in
                DispatchQueue.main.async {
                    guard let self, !self.closedByUser, self.connection == nil else {
                        conn.cancel()
                        return
                    }
                    self.connection = conn
                    self.attach(conn)
                    conn.start(queue: self.queue)
                }
            }
            l.stateUpdateHandler = { [weak self] state in
                DispatchQueue.main.async {
                    guard let self else { return }
                    switch state {
                    case .ready:
                        if let c = self.listenCont {
                            self.listenCont = nil
                            c.resume(returning: true)
                        }
                    case .failed:
                        if let c = self.listenCont {
                            self.listenCont = nil
                            c.resume(returning: false)
                        } else if !self.closedByUser, self.listener === l {
                            self.listener = nil
                            self.onLost?()
                        }
                    case .cancelled:
                        if let c = self.listenCont {
                            self.listenCont = nil
                            c.resume(returning: false)
                        }
                    default:
                        break
                    }
                }
            }
            let ok = await withCheckedContinuation { cont in
                listenCont = cont
                l.start(queue: queue)
            }
            if ok { return true }
            l.cancel()
            if listener === l { listener = nil }
            if attempt < 7 {
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
        }
        return false
    }

    // MARK: Send / close

    func send(_ message: LinkMessage) {
        guard let conn = connection, let data = Self.encode(message) else { return }
        conn.send(content: data, completion: .contentProcessed { _ in })
    }

    func close() {
        closedByUser = true
        established = false
        heartbeat?.invalidate()
        heartbeat = nil
        connectCont?.resume(returning: false)
        connectCont = nil
        listenCont?.resume(returning: false)
        listenCont = nil
        if let conn = connection {
            if let bye = Self.encode(.bye) {
                conn.send(content: bye, completion: .contentProcessed { _ in conn.cancel() })
            } else {
                conn.cancel()
            }
            Task { try? await Task.sleep(nanoseconds: 600_000_000); conn.cancel() }
        }
        connection = nil
        listener?.cancel()
        listener = nil
        rx = Data()
        peerHello = nil
    }

    // MARK: - Internals

    private static func encode(_ message: LinkMessage) -> Data? {
        guard var data = try? JSONEncoder().encode(message) else { return nil }
        data.append(0x0A)
        return data
    }

    private func attach(_ conn: NWConnection) {
        conn.stateUpdateHandler = { [weak self] state in
            DispatchQueue.main.async {
                guard let self, self.connection === conn else { return }
                switch state {
                case .ready:
                    if let hello = self.localHello { self.send(.hello(hello)) }
                case .failed, .cancelled:
                    self.handleDisconnect()
                default:
                    break
                }
            }
        }
        receive(conn)
    }

    private func receive(_ conn: NWConnection) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { [weak self] data, _, isComplete, error in
            DispatchQueue.main.async {
                guard let self, self.connection === conn else { return }
                if let data, !data.isEmpty {
                    self.lastRx = Date()
                    self.rx.append(data)
                    self.drain()
                }
                if isComplete || error != nil {
                    self.handleDisconnect()
                    return
                }
                self.receive(conn)
            }
        }
    }

    private func drain() {
        while let idx = rx.firstIndex(of: 0x0A) {
            let line = rx[rx.startIndex..<idx]
            rx.removeSubrange(rx.startIndex...idx)
            guard !line.isEmpty,
                  let msg = try? JSONDecoder().decode(LinkMessage.self, from: Data(line)) else { continue }
            switch msg {
            case .hello(let h):
                guard h.magic == "TBFS-1" else {
                    handleDisconnect()
                    return
                }
                peerHello = h
                if !established {
                    established = true
                    lastRx = Date()
                    startHeartbeat()
                    if let cont = connectCont {
                        connectCont = nil
                        cont.resume(returning: true)
                    }
                    onAccepted?(h)
                }
            case .bye:
                established = false
                heartbeat?.invalidate()
                heartbeat = nil
                onMessage?(msg)
            default:
                onMessage?(msg)
            }
        }
    }

    private func startHeartbeat() {
        heartbeat?.invalidate()
        lastRx = Date()
        heartbeat = Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.established else { return }
                if Date().timeIntervalSince(self.lastRx) > 15 {
                    self.handleDisconnect()
                    return
                }
                self.send(.beat)
            }
        }
    }

    private func handleDisconnect() {
        let wasEstablished = established
        established = false
        heartbeat?.invalidate()
        heartbeat = nil
        connection?.cancel()
        connection = nil
        // A lost session must not keep accepting new peers behind the
        // link-lost alert; reconnecting goes through setup again.
        listener?.cancel()
        listener = nil
        rx = Data()
        if let cont = connectCont {
            connectCont = nil
            cont.resume(returning: false)
        }
        if wasEstablished && !closedByUser {
            onLost?()
        }
    }
}