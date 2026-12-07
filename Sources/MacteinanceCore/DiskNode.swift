import Foundation

public final class DiskNode: Sendable, Identifiable {
    public enum Kind: Sendable {
        case directory
        case file
    }

    public let name: String
    public let kind: Kind
    public let size: Int64
    public let fileCount: Int
    public let children: [DiskNode]
    public let smallerSize: Int64
    public let smallerCount: Int

    public init(
        name: String,
        kind: Kind,
        size: Int64,
        fileCount: Int,
        children: [DiskNode] = [],
        smallerSize: Int64 = 0,
        smallerCount: Int = 0
    ) {
        self.name = name
        self.kind = kind
        self.size = size
        self.fileCount = fileCount
        self.children = children
        self.smallerSize = smallerSize
        self.smallerCount = smallerCount
    }

    public var id: ObjectIdentifier { ObjectIdentifier(self) }

    public var isDirectory: Bool { kind == .directory }

    public func descendants(along names: [String]) -> [DiskNode] {
        var chain: [DiskNode] = []
        var cursor = self
        for name in names {
            guard let next = cursor.children.first(where: { $0.name == name }) else { break }
            chain.append(next)
            cursor = next
        }
        return chain
    }

    public func removing(_ chain: ArraySlice<DiskNode>) -> DiskNode {
        guard let first = chain.first, let index = children.firstIndex(where: { $0 === first }) else { return self }
        var updated = children
        let removedSize: Int64
        let removedFiles: Int
        if chain.count == 1 {
            updated.remove(at: index)
            removedSize = first.size
            removedFiles = first.fileCount
        } else {
            let replacement = first.removing(chain.dropFirst())
            updated[index] = replacement
            updated.sort { $0.size > $1.size }
            removedSize = first.size - replacement.size
            removedFiles = first.fileCount - replacement.fileCount
        }
        return DiskNode(
            name: name,
            kind: kind,
            size: size - removedSize,
            fileCount: fileCount - removedFiles,
            children: updated,
            smallerSize: smallerSize,
            smallerCount: smallerCount
        )
    }
}

public struct DiskMeasurement: Sendable, Equatable {
    public let size: Int64
    public let fileCount: Int
}

public struct VolumeInfo: Sendable, Equatable {
    public let name: String
    public let total: Int64
    public let available: Int64
    public let free: Int64

    public var used: Int64 { total - available }
    public var purgeable: Int64 { max(0, available - free) }

    public static func load(for url: URL) -> VolumeInfo? {
        let keys: Set<URLResourceKey> = [
            .volumeNameKey,
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
        ]
        guard
            let values = try? url.resourceValues(forKeys: keys),
            let total = values.volumeTotalCapacity,
            let free = values.volumeAvailableCapacity
        else { return nil }
        let important = values.volumeAvailableCapacityForImportantUsage ?? Int64(free)
        return VolumeInfo(
            name: values.volumeName ?? url.path,
            total: Int64(total),
            available: max(important, Int64(free)),
            free: Int64(free)
        )
    }
}

public enum FullDiskAccess {
    public static func isGranted(home: URL) -> Bool {
        let probe = home.appendingPathComponent("Library/Application Support/com.apple.TCC/TCC.db").path
        let descriptor = open(probe, O_RDONLY)
        if descriptor >= 0 {
            close(descriptor)
            return true
        }
        return errno == ENOENT
    }
}
