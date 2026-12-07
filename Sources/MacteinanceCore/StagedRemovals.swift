import Foundation

public struct StagedRemovals: Sendable {
    private static let detachedExtension = "detached"

    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    public init(home: URL) {
        directory = home.appendingPathComponent("Library/Application Support/Macteinance/Deleting.noindex")
    }

    func reserve() throws -> URL {
        if !FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var excluded = URLResourceValues()
            excluded.isExcludedFromBackup = true
            var target = directory
            try? target.setResourceValues(excluded)
        }
        return directory.appendingPathComponent(UUID().uuidString)
    }

    func detach(_ slot: URL) throws {
        try FileManager.default.moveItem(at: slot, to: slot.appendingPathExtension(Self.detachedExtension))
    }

    public func pending() -> [URL] {
        let contents = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return contents.filter { $0.pathExtension == Self.detachedExtension }
    }

    public func purge(_ staged: URL) async -> String? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    try FileManager.default.removeItem(at: staged)
                    continuation.resume(returning: nil)
                } catch {
                    continuation.resume(returning: error.localizedDescription)
                }
            }
        }
    }
}
