import Foundation
import Combine
import SwiftUI

/// The waiting side of a session. It never runs rsync itself: it asks the
/// initiator to pull selected files, and mirrors the task snapshots the
/// initiator broadcasts so both screens show the same queue.
@MainActor
final class GuestSession: ObservableObject, TransferModel {
    @Published private(set) var tasks: [TransferTask] = []
    @Published private(set) var sessionBytes: Int64 = 0
    @Published private(set) var hostHello: LinkHello?

    var onFinished: ((HistoryRecord) -> Void)?
    private weak var link: PeerLink?
    private var recordedIDs: Set<UUID> = []

    var hostLabel: String {
        guard let h = hostHello else { return "对端" }
        if let ip = h.ip { return "\(h.username)@\(ip)" }
        return h.name
    }

    var sendTarget: String {
        guard let h = hostHello else { return "对端" }
        return "\(hostLabel):\(h.hostReceiveDir ?? "~/Downloads")"
    }

    var receiveTarget: String { hostHello?.guestDestDir ?? "~/Downloads" }

    func configure(link: PeerLink, hello: LinkHello) {
        self.link = link
        hostHello = hello
        tasks = []
        sessionBytes = 0
        recordedIDs = []
    }

    func reset() {
        link = nil
        hostHello = nil
        tasks = []
        sessionBytes = 0
        recordedIDs = []
    }

    func apply(_ snapshot: LinkSnapshot) {
        let knownTerminal = Set(tasks.filter { $0.state.isTerminal }.map(\.id))
        var mirrored = snapshot.tasks.map { TransferTask(snapshot: $0, flipOrigin: true) }
        let ids = Set(snapshot.tasks.map(\.id))
        // Keep local placeholders the host hasn't acknowledged yet.
        mirrored += tasks.filter { !ids.contains($0.id) && ($0.state == .preparing || $0.state == .cancelled) }
        tasks = mirrored
        sessionBytes = snapshot.sessionBytes
        for task in mirrored where !task.state.isTerminal {
            recordedIDs.remove(task.id)
        }
        for task in mirrored where task.state.isTerminal
            && !knownTerminal.contains(task.id) && !recordedIDs.contains(task.id) {
            recordedIDs.insert(task.id)
            onFinished?(record(for: task))
        }
    }

    // MARK: - TransferModel

    func enqueue(urls: [URL]) {
        guard let link else { return }
        for url in urls {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
            var task = TransferTask(url: url, name: url.lastPathComponent, isDirectory: isDir.boolValue)
            task.origin = .local
            tasks.append(task)
            let id = task.id
            let name = url.lastPathComponent
            let isDirectory = isDir.boolValue
            Task {
                let sizes = await Task.detached(priority: .userInitiated) {
                    TransferEngine.computeSizes(for: url)
                }.value
                guard let i = self.tasks.firstIndex(where: { $0.id == id }),
                      self.tasks[i].state == .preparing else { return }
                self.tasks[i].totalBytes = sizes.total
                link.send(.sendRequest([RemoteFile(id: id, path: url.path, name: name,
                                                   isDirectory: isDirectory,
                                                   totalBytes: sizes.total, sizeMap: sizes.map)]))
            }
        }
    }

    func cancel(id: UUID) {
        if let i = tasks.firstIndex(where: { $0.id == id }), tasks[i].state == .preparing {
            tasks[i].state = .cancelled
            tasks[i].endDate = Date()
            recordedIDs.insert(id)
            onFinished?(record(for: tasks[i]))
            return
        }
        link?.send(.cancel(id))
    }

    func retry(id: UUID) {
        link?.send(.retry(id))
    }

    func clearFinished() {
        tasks.removeAll { $0.state.isTerminal }
        link?.send(.clearFinished)
    }

    private func record(for task: TransferTask) -> HistoryRecord {
        let outcome: HistoryRecord.Outcome
        var error: String?
        switch task.state {
        case .completed: outcome = .success
        case .failed(let m): outcome = .failed; error = m
        case .cancelled: outcome = .cancelled
        default: outcome = .failed
        }
        let duration = task.endDate?.timeIntervalSince(task.startDate ?? task.endDate ?? Date()) ?? 0
        return HistoryRecord(
            name: task.name,
            isDirectory: task.isDirectory,
            bytes: task.state == .completed ? task.totalBytes : task.transferredBytes,
            duration: max(0, duration),
            date: Date(),
            peer: hostLabel,
            destination: task.origin == .local ? (hostHello?.hostReceiveDir ?? "") : (hostHello?.guestDestDir ?? ""),
            outcome: outcome,
            error: error,
            direction: task.origin == .local ? .send : .receive)
    }
}