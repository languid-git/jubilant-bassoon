import Foundation
import AMSMB2

final class SMBBackend: FileBackend, @unchecked Sendable {
    let displayName: String
    let rootPath: String
    private let client: SMB2Manager
    private let share: String
    private let lock = NSLock()
    private var connected = false

    init(name: String, connection c: Connection, password: String) throws {
        var comps = URLComponents()
        comps.scheme = "smb"
        comps.host = c.host
        comps.port = c.port
        let user = c.username.isEmpty ? "guest" : c.username
        guard !c.share.isEmpty, let url = comps.url,
              let manager = SMB2Manager(
                url: url,
                credential: URLCredential(user: user, password: password, persistence: .forSession))
        else { throw FileError.invalid("Check the server address and share name.") }
        self.client = manager
        self.share = c.share
        self.displayName = name
        self.rootPath = c.basePath.hasPrefix("/") ? c.basePath : "/" + c.basePath
    }

    private func connect() async throws {
        if lock.withLock({ connected }) { return }
        try await withCheckedThrowingContinuation { (k: CheckedContinuation<Void, Error>) in
            client.connectShare(name: share) { error in
                if let error { k.resume(throwing: error) } else { k.resume() }
            }
        }
        lock.withLock { connected = true }
    }

    /// Runs a completion-handler call that reports only an optional error.
    private func op(
        _ body: (@escaping @Sendable (Error?) -> Void) -> Void
    ) async throws {
        try await connect()

        try await withCheckedThrowingContinuation {
            (k: CheckedContinuation<Void, Error>) in

            body { error in
                if let error {
                    k.resume(throwing: error)
                } else {
                    k.resume()
                }
            }
        }
    }

    func list(_ path: String) async throws -> [FileItem] {
        try await connect()
        let entries: [[URLResourceKey: any Sendable]] =
            try await withCheckedThrowingContinuation { k in
                client.contentsOfDirectory(atPath: path) {
                    k.resume(with: $0)
                }
        }
        return entries.compactMap { e in
            guard let name = e[.nameKey] as? String, name != ".", name != ".." else { return nil }
            let isDir = (e[.isDirectoryKey] as? Bool) ?? false
            let size = (e[.fileSizeKey] as? NSNumber)?.int64Value
            return FileItem(path: PathUtil.join(path, name), name: name, isDirectory: isDir,
                            size: isDir ? nil : size,
                            modified: e[.contentModificationDateKey] as? Date)
        }
    }

    func makeDirectory(named name: String, in directory: String) async throws {
        try await op { done in client.createDirectory(atPath: PathUtil.join(directory, name), completionHandler: done) }
    }

    func delete(_ item: FileItem) async throws {
        try await op { done in client.removeItem(atPath: item.path, completionHandler: done) }
    }

    func rename(_ item: FileItem, to newName: String) async throws {
        let dest = PathUtil.join(PathUtil.parent(item.path), newName)
        try await op { done in client.moveItem(atPath: item.path, toPath: dest, completionHandler: done) }
    }

    func move(_ item: FileItem, toDirectory directory: String) async throws {
        let dest = PathUtil.join(directory, item.name)
        try await op { done in client.moveItem(atPath: item.path, toPath: dest, completionHandler: done) }
    }

    func download(_ item: FileItem, to localURL: URL,
                  progress: @escaping @Sendable (Double) -> Void) async throws {
        try? FileManager.default.removeItem(at: localURL)
        try await op { done in
            client.downloadItem(atPath: item.path, to: localURL, progress: { read, total in
                progress(total > 0 ? Double(read) / Double(total) : 0)
                return true
            }, completionHandler: done)
        }
    }

    func upload(from localURL: URL, named name: String, toDirectory directory: String,
                progress: @escaping @Sendable (Double) -> Void) async throws {
        let total = Double((try? localURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        let dest = PathUtil.join(directory, name)
        try await op { done in
            client.uploadItem(at: localURL, toPath: dest, progress: { sent in
                progress(total > 0 ? Double(sent) / total : 0)
                return true
            }, completionHandler: done)
        }
    }
}
