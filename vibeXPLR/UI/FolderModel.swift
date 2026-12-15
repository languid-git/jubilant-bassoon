import Foundation
import Observation

enum SortOrder: String, CaseIterable, Identifiable {
    case name, date, size
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
}

@Observable @MainActor
final class FolderModel {
    let backend: FileBackend
    let directory: String

    var items: [FileItem] = []
    var isLoading = false
    var errorMessage: String?
    var actionError: String?
    var busyMessage: String?
    var sort: SortOrder = .name

    init(backend: FileBackend, directory: String) {
        self.backend = backend
        self.directory = directory
    }

    var sorted: [FileItem] {
        items.sorted { a, b in
            if a.isDirectory != b.isDirectory { return a.isDirectory }
            switch sort {
            case .name: return a.name.localizedStandardCompare(b.name) == .orderedAscending
            case .date: return (a.modified ?? .distantPast) > (b.modified ?? .distantPast)
            case .size: return (a.size ?? 0) > (b.size ?? 0)
            }
        }
    }

    func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            items = try await backend.list(directory)
            errorMessage = nil
        } catch is CancellationError {
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func perform(_ message: String? = nil, _ work: () async throws -> Void) async {
        if let message { busyMessage = message }
        defer { busyMessage = nil }
        do { try await work() } catch { actionError = error.localizedDescription }
        await load()
    }

    func createFolder(_ name: String) async {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { return }
        await perform { try await backend.makeDirectory(named: n, in: directory) }
    }

    func rename(_ item: FileItem, to name: String) async {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty, n != item.name else { return }
        await perform { try await backend.rename(item, to: n) }
    }

    func delete(_ items: [FileItem]) async {
        await perform("Deleting…") {
            for item in items { try await backend.delete(item) }
        }
    }

    // MARK: Archives (local storage only in the MVP)

    func extract(_ item: FileItem) async {
        await perform("Extracting…") {
            _ = try await ArchiveService.extract(URL(fileURLWithPath: item.path))
        }
    }

    func compress(_ items: [FileItem]) async {
        await perform("Compressing…") {
            _ = try await ArchiveService.compress(items.map { URL(fileURLWithPath: $0.path) },
                                                  in: URL(fileURLWithPath: directory))
        }
    }

    // MARK: Opening

    /// Returns a local file URL for the item, downloading it first when the backend is remote.
    func materialize(_ item: FileItem) async -> URL? {
        if backend is LocalBackend { return URL(fileURLWithPath: item.path) }
        busyMessage = "Downloading \(item.name)…"
        defer { busyMessage = nil }
        do {
            let fm = FileManager.default
            let dir = fm.temporaryDirectory.appendingPathComponent("open-\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let dest = dir.appendingPathComponent(item.name)
            try await backend.download(item, to: dest) { _ in }
            return dest
        } catch {
            actionError = error.localizedDescription
            return nil
        }
    }
}
