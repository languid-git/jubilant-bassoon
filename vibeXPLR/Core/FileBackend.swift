import Foundation

/// One abstraction over local folders and every remote protocol.
/// Paths are backend-specific absolute strings.
protocol FileBackend: AnyObject, Sendable {
    var displayName: String { get }
    var rootPath: String { get }

    func list(_ path: String) async throws -> [FileItem]
    func makeDirectory(named name: String, in directory: String) async throws
    func delete(_ item: FileItem) async throws
    func rename(_ item: FileItem, to newName: String) async throws
    func move(_ item: FileItem, toDirectory directory: String) async throws
    func download(_ item: FileItem, to localURL: URL,
                  progress: @escaping @Sendable (Double) -> Void) async throws
    func upload(from localURL: URL, named name: String, toDirectory directory: String,
                progress: @escaping @Sendable (Double) -> Void) async throws
}

extension FileManager {
    /// "name.ext" -> "name 2.ext" when something already exists at `url`.
    func uniqueURL(for url: URL) -> URL {
        guard fileExists(atPath: url.path) else { return url }
        let dir = url.deletingLastPathComponent()
        let base = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        var n = 2
        while true {
            let name = ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)"
            let candidate = dir.appendingPathComponent(name)
            if !fileExists(atPath: candidate.path) { return candidate }
            n += 1
        }
    }
}
