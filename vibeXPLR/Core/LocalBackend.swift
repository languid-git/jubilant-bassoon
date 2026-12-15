import Foundation

final class LocalBackend: FileBackend, @unchecked Sendable {
    let displayName: String
    let rootURL: URL
    private let scoped: Bool
    var rootPath: String { rootURL.path }

    init(name: String, rootURL: URL, scoped: Bool) {
        self.displayName = name
        self.rootURL = rootURL
        self.scoped = scoped
        if scoped { _ = rootURL.startAccessingSecurityScopedResource() }
    }

    deinit {
        if scoped { rootURL.stopAccessingSecurityScopedResource() }
    }

    /// The app's own Documents folder (visible in the Files app thanks to UIFileSharingEnabled).
    static func appStorage(name: String) -> LocalBackend {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return LocalBackend(name: name, rootURL: docs, scoped: false)
    }

    func list(_ path: String) async throws -> [FileItem] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
        let urls = try FileManager.default.contentsOfDirectory(
            at: URL(fileURLWithPath: path), includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])
        return urls.map { u in
            let v = try? u.resourceValues(forKeys: Set(keys))
            return FileItem(path: u.path, name: u.lastPathComponent,
                            isDirectory: v?.isDirectory ?? false,
                            size: v?.fileSize.map(Int64.init),
                            modified: v?.contentModificationDate)
        }
    }

    func makeDirectory(named name: String, in directory: String) async throws {
        try FileManager.default.createDirectory(
            at: URL(fileURLWithPath: PathUtil.join(directory, name)), withIntermediateDirectories: true)
    }

    func delete(_ item: FileItem) async throws {
        try FileManager.default.removeItem(atPath: item.path)
    }

    func rename(_ item: FileItem, to newName: String) async throws {
        let dest = PathUtil.join(PathUtil.parent(item.path), newName)
        try FileManager.default.moveItem(atPath: item.path, toPath: dest)
    }

    func move(_ item: FileItem, toDirectory directory: String) async throws {
        let fm = FileManager.default
        let dest = fm.uniqueURL(for: URL(fileURLWithPath: PathUtil.join(directory, item.name)))
        try fm.moveItem(at: URL(fileURLWithPath: item.path), to: dest)
    }

    func download(_ item: FileItem, to localURL: URL,
                  progress: @escaping @Sendable (Double) -> Void) async throws {
        let fm = FileManager.default
        try? fm.removeItem(at: localURL)
        try fm.copyItem(at: URL(fileURLWithPath: item.path), to: localURL)
        progress(1)
    }

    func upload(from localURL: URL, named name: String, toDirectory directory: String,
                progress: @escaping @Sendable (Double) -> Void) async throws {
        try copyIn(localURL, named: name, toDirectory: directory)
        progress(1)
    }

    /// Fast path used for local -> local copies.
    func copyIn(_ source: URL, named name: String, toDirectory directory: String) throws {
        let fm = FileManager.default
        let dest = fm.uniqueURL(for: URL(fileURLWithPath: PathUtil.join(directory, name)))
        try fm.copyItem(at: source, to: dest)
    }
}
