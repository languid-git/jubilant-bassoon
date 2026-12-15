import Foundation
import FilesProvider

/// WebDAV and FTP, both served by the FilesProvider library.
final class RemoteProviderBackend: FileBackend, @unchecked Sendable {
    let displayName: String
    let rootPath: String
    private let provider: FileProvider

    init(name: String, connection c: Connection, password: String) throws {
        let credential = c.username.isEmpty
            ? nil
            : URLCredential(user: c.username, password: password, persistence: .forSession)
        let normalizedPath = c.basePath.hasPrefix("/") ? c.basePath : "/" + c.basePath
        var comps = URLComponents()
        comps.host = c.host
        comps.port = c.port

        switch c.proto {
        case .webdav:
            comps.scheme = c.useTLS ? "https" : "http"
            comps.path = normalizedPath
            guard let url = comps.url, let p = WebDAVFileProvider(baseURL: url, credential: credential)
            else { throw FileError.invalid("Check the WebDAV address.") }
            provider = p
            rootPath = "/"
        case .ftp:
            comps.scheme = "ftp"
            guard let url = comps.url, let p = FTPFileProvider(baseURL: url, mode: .passive, credential: credential)
            else { throw FileError.invalid("Check the FTP address.") }
            provider = p
            rootPath = normalizedPath
        default:
            throw FileError.unsupported("This protocol isn't handled by this backend.")
        }
        displayName = name
    }

    private func run(progress: (@Sendable (Double) -> Void)? = nil,
                     _ start: (@escaping (Error?) -> Void) -> Progress?) async throws {
        var observation: NSKeyValueObservation?
        defer { observation?.invalidate() }
        try await withCheckedThrowingContinuation { (k: CheckedContinuation<Void, Error>) in
            let p = start { error in
                if let error { k.resume(throwing: error) } else { k.resume() }
            }
            if let progress {
                observation = p?.observe(\.fractionCompleted) { prog, _ in progress(prog.fractionCompleted) }
            }
        }
    }

    func list(_ path: String) async throws -> [FileItem] {
        try await withCheckedThrowingContinuation { (k: CheckedContinuation<[FileItem], Error>) in
            provider.contentsOfDirectory(path: path) { objects, error in
                if let error { k.resume(throwing: error); return }
                k.resume(returning: objects.map {
                    FileItem(path: $0.path, name: $0.name, isDirectory: $0.isDirectory,
                             size: $0.size >= 0 ? $0.size : nil, modified: $0.modifiedDate)
                })
            }
        }
    }

    func makeDirectory(named name: String, in directory: String) async throws {
        try await run { done in provider.create(folder: name, at: directory, completionHandler: done) }
    }

    func delete(_ item: FileItem) async throws {
        try await run { done in provider.removeItem(path: item.path, completionHandler: done) }
    }

    func rename(_ item: FileItem, to newName: String) async throws {
        let dest = PathUtil.join(PathUtil.parent(item.path), newName)
        try await run { done in provider.moveItem(path: item.path, to: dest, overwrite: false, completionHandler: done) }
    }

    func move(_ item: FileItem, toDirectory directory: String) async throws {
        let dest = PathUtil.join(directory, item.name)
        try await run { done in provider.moveItem(path: item.path, to: dest, overwrite: false, completionHandler: done) }
    }

    func download(_ item: FileItem, to localURL: URL,
                  progress: @escaping @Sendable (Double) -> Void) async throws {
        try? FileManager.default.removeItem(at: localURL)
        try await run(progress: progress) { done in
            provider.copyItem(path: item.path, toLocalURI: localURL, overwrite: true, completionHandler: done)
        }
    }

    func upload(from localURL: URL, named name: String, toDirectory directory: String,
                progress: @escaping @Sendable (Double) -> Void) async throws {
        let dest = PathUtil.join(directory, name)
        try await run(progress: progress) { done in
            provider.copyItem(localFile: localURL, to: dest, overwrite: true, completionHandler: done)
        }
    }
}
