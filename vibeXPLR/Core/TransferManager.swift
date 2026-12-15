import Foundation
import Observation
import UIKit

@Observable @MainActor
final class TransferManager {
    struct Job: Identifiable {
        enum State { case running, done, failed }
        let id = UUID()
        var title: String
        var progress: Double = 0
        var state: State = .running
        var message: String?
    }

    struct Clipboard {
        let items: [FileItem]
        let source: FileBackend
        let isMove: Bool
    }

    private(set) var jobs: [Job] = []
    var clipboard: Clipboard?

    // MARK: Clipboard

    func setClipboard(_ items: [FileItem], from backend: FileBackend, move: Bool) {
        clipboard = Clipboard(items: items, source: backend, isMove: move)
    }

    func paste(into dest: FileBackend, directory: String) async {
        guard let clip = clipboard else { return }
        let items = clip.items, src = clip.source, move = clip.isMove
        let count = Double(items.count)
        await runJob(move ? "Moving \(items.count) item(s)" : "Copying \(items.count) item(s)") { report in
            for (i, item) in items.enumerated() {
                let base = Double(i) / count, span = 1 / count
                if move && src === dest {
                    try await dest.move(item, toDirectory: directory)
                } else {
                    try await Self.copyRecursive(item, from: src, to: dest, directory: directory) {
                        report(base + $0 * span)
                    }
                    if move { try await src.delete(item) }
                }
                report(base + span)
            }
        }
        if move { clipboard = nil }
    }

    /// Imports files picked through the system document picker.
    func upload(urls: [URL], into dest: FileBackend, directory: String) async {
        let count = Double(max(urls.count, 1))
        await runJob("Importing \(urls.count) file(s)") { report in
            for (i, url) in urls.enumerated() {
                let base = Double(i) / count, span = 1 / count
                try await dest.upload(from: url, named: url.lastPathComponent, toDirectory: directory) {
                    report(base + $0 * span)
                }
            }
        }
    }

    func dismiss(_ job: Job) { jobs.removeAll { $0.id == job.id } }

    // MARK: Engine

    nonisolated static func copyRecursive(_ item: FileItem, from src: FileBackend, to dst: FileBackend,
                                          directory: String,
                                          progress: @escaping @Sendable (Double) -> Void) async throws {
        if src === dst, directory == item.path || directory.hasPrefix(item.path + "/") {
            throw FileError.invalid("A folder can't be copied into itself.")
        }
        if let l = src as? LocalBackend, let d = dst as? LocalBackend, !item.isDirectory {
            try d.copyIn(URL(fileURLWithPath: item.path), named: item.name, toDirectory: directory)
            _ = l
            progress(1)
            return
        }
        if item.isDirectory {
            try? await dst.makeDirectory(named: item.name, in: directory)
            let newDir = PathUtil.join(directory, item.name)
            for child in try await src.list(item.path) {
                try await copyRecursive(child, from: src, to: dst, directory: newDir) { _ in }
            }
            progress(1)
        } else {
            let fm = FileManager.default
            let tmp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: tmp) }
            let local = tmp.appendingPathComponent(item.name)
            try await src.download(item, to: local) { progress($0 * 0.5) }
            try await dst.upload(from: local, named: item.name, toDirectory: directory) { progress(0.5 + $0 * 0.5) }
        }
    }

    private func runJob(_ title: String,
                        _ work: (_ report: @escaping @Sendable (Double) -> Void) async throws -> Void) async {
        let job = Job(title: title)
        let jobID = job.id
        jobs.append(job)

        // Grants a short grace period if the user leaves the app mid-transfer.
        var bg = UIBackgroundTaskIdentifier.invalid
        bg = UIApplication.shared.beginBackgroundTask(withName: "vibeXPLR transfer") {
            UIApplication.shared.endBackgroundTask(bg)
        }
        defer { if bg != .invalid { UIApplication.shared.endBackgroundTask(bg) } }

        do {
            try await work { [weak self] value in
                Task { @MainActor in self?.update(jobID) { $0.progress = value } }
            }
            update(jobID) { $0.progress = 1; $0.state = .done }
            try? await Task.sleep(for: .seconds(1.5))
            jobs.removeAll { $0.id == jobID }
        } catch {
            update(jobID) { $0.state = .failed; $0.message = error.localizedDescription }
        }
    }

    private func update(_ id: UUID, _ change: (inout Job) -> Void) {
        guard let idx = jobs.firstIndex(where: { $0.id == id }) else { return }
        change(&jobs[idx])
    }
}
