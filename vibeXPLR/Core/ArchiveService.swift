import Foundation
import ZIPFoundation

enum ArchiveService {
    /// Extracts `archive` into a sibling folder named after it and returns that folder.
    static func extract(_ archive: URL) async throws -> URL {
        try await Task.detached(priority: .userInitiated) { () throws -> URL in
            let fm = FileManager.default
            let dest = fm.uniqueURL(for: archive.deletingPathExtension())
            try fm.createDirectory(at: dest, withIntermediateDirectories: true)
            try fm.unzipItem(at: archive, to: dest)
            return dest
        }.value
    }

    /// Zips one or more local items into `directory` and returns the new archive.
    static func compress(_ sources: [URL], in directory: URL) async throws -> URL {
        try await Task.detached(priority: .userInitiated) { () throws -> URL in
            let fm = FileManager.default
            let name = sources.count == 1 ? sources[0].deletingPathExtension().lastPathComponent : "Archive"
            let dest = fm.uniqueURL(for: directory.appendingPathComponent(name + ".zip"))
            if sources.count == 1 {
                try fm.zipItem(at: sources[0], to: dest, compressionMethod: .deflate)
            } else {
                let staging = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
                try fm.createDirectory(at: staging, withIntermediateDirectories: true)
                defer { try? fm.removeItem(at: staging) }
                for s in sources {
                    try fm.copyItem(at: s, to: staging.appendingPathComponent(s.lastPathComponent))
                }
                try fm.zipItem(at: staging, to: dest, shouldKeepParent: false, compressionMethod: .deflate)
            }
            return dest
        }.value
    }
}
