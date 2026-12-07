import Foundation

public struct DiskSnapshot: Sendable {
    public static let dataVolumePath = "/System/Volumes/Data"

    public let rootPath: String
    public let date: Date
    public let seconds: Double
    public let unreadable: Int
    public let root: DiskNode

    public init(rootPath: String, date: Date, seconds: Double, unreadable: Int, root: DiskNode) {
        self.rootPath = rootPath
        self.date = date
        self.seconds = seconds
        self.unreadable = unreadable
        self.root = root
    }

    public init?(encoded data: Data) {
        var reader = SnapshotReader(bytes: [UInt8](data))
        guard
            reader.take(SnapshotFormat.magic.count).map(Array.init) == SnapshotFormat.magic,
            let rootPath = reader.text(),
            let date = reader.fixed(),
            let seconds = reader.fixed(),
            let unreadable = reader.number(),
            let root = reader.node(depth: 0),
            reader.isAtEnd
        else { return nil }
        self.init(
            rootPath: rootPath,
            date: Date(timeIntervalSinceReferenceDate: Double(bitPattern: date)),
            seconds: Double(bitPattern: seconds),
            unreadable: Int(truncatingIfNeeded: unreadable),
            root: root
        )
    }

    public func encoded() -> Data {
        var writer = SnapshotWriter()
        writer.bytes.append(contentsOf: SnapshotFormat.magic)
        writer.write(rootPath)
        writer.write(fixed: date.timeIntervalSinceReferenceDate.bitPattern)
        writer.write(fixed: seconds.bitPattern)
        writer.write(UInt64(truncatingIfNeeded: unreadable))
        writer.write(root)
        return Data(writer.bytes)
    }

    public static func load(from url: URL, rootPath: String) -> DiskSnapshot? {
        guard
            let data = try? Data(contentsOf: url),
            let snapshot = DiskSnapshot(encoded: data),
            snapshot.rootPath == rootPath
        else { return nil }
        return snapshot
    }

    public func save(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoded().write(to: url, options: .atomic)
    }

    public static func realPath(of path: String) -> String {
        guard let resolved = realpath(path, nil) else { return path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    public static func realPath(ofEntry path: String) -> String {
        let path = path as NSString
        return (realPath(of: path.deletingLastPathComponent) as NSString).appendingPathComponent(path.lastPathComponent)
    }

    public static func names(of path: String, under rootPath: String) -> [String]? {
        let prefix = rootPath == dataVolumePath || rootPath == "/" ? "" : rootPath
        guard path.hasPrefix(prefix + "/") else { return nil }
        return path.dropFirst(prefix.count + 1).split(separator: "/").map(String.init)
    }

    public func chain(toPath path: String) -> [DiskNode]? {
        Self.chain(toPath: path, under: rootPath, in: root)
    }

    public func size(ofPath path: String) -> Int64? {
        chain(toPath: path)?.last?.size
    }

    public func with(root: DiskNode) -> DiskSnapshot {
        DiskSnapshot(rootPath: rootPath, date: date, seconds: seconds, unreadable: unreadable, root: root)
    }

    public func removing(paths: [String]) -> DiskSnapshot? {
        var tree = root
        for path in paths {
            guard let chain = Self.chain(toPath: path, under: rootPath, in: tree) else { continue }
            tree = tree.removing(chain[...])
        }
        return tree === root ? nil : with(root: tree)
    }

    private static func chain(toPath path: String, under rootPath: String, in root: DiskNode) -> [DiskNode]? {
        guard let names = names(of: path, under: rootPath), !names.isEmpty else { return nil }
        let chain = root.descendants(along: names)
        return chain.count == names.count ? chain : nil
    }
}

private enum SnapshotFormat {
    static let magic = Array("MTSCAN1\n".utf8)
    static let maximumDepth = 512
}

private struct SnapshotWriter {
    var bytes: [UInt8] = []

    mutating func write(_ value: UInt64) {
        var value = value
        while value >= 0x80 {
            bytes.append(UInt8(truncatingIfNeeded: value) | 0x80)
            value >>= 7
        }
        bytes.append(UInt8(value))
    }

    mutating func write(fixed value: UInt64) {
        for shift in stride(from: 0, to: 64, by: 8) {
            bytes.append(UInt8(truncatingIfNeeded: value >> UInt64(shift)))
        }
    }

    mutating func write(_ text: String) {
        write(UInt64(text.utf8.count))
        bytes.append(contentsOf: text.utf8)
    }

    mutating func write(_ node: DiskNode) {
        write(node.name)
        bytes.append(node.isDirectory ? 1 : 0)
        write(UInt64(bitPattern: node.size))
        write(UInt64(truncatingIfNeeded: node.fileCount))
        write(UInt64(bitPattern: node.smallerSize))
        write(UInt64(truncatingIfNeeded: node.smallerCount))
        write(UInt64(node.children.count))
        for child in node.children { write(child) }
    }
}

private struct SnapshotReader {
    let bytes: [UInt8]
    var offset = 0

    var isAtEnd: Bool { offset == bytes.count }

    mutating func take(_ count: Int) -> ArraySlice<UInt8>? {
        guard count <= bytes.count - offset else { return nil }
        defer { offset += count }
        return bytes[offset..<offset + count]
    }

    mutating func number() -> UInt64? {
        var value: UInt64 = 0
        var shift: UInt64 = 0
        while shift < 64, let next = take(1)?.first {
            value |= UInt64(next & 0x7F) << shift
            if next & 0x80 == 0 { return value }
            shift += 7
        }
        return nil
    }

    mutating func fixed() -> UInt64? {
        take(8)?.enumerated().reduce(UInt64(0)) { $0 | UInt64($1.element) << UInt64($1.offset * 8) }
    }

    mutating func text() -> String? {
        guard let length = number(), length <= UInt64(bytes.count - offset), let utf8 = take(Int(length)) else { return nil }
        return String(validating: utf8, as: UTF8.self)
    }

    mutating func node(depth: Int) -> DiskNode? {
        guard
            depth < SnapshotFormat.maximumDepth,
            let name = text(),
            let kind = take(1)?.first, kind <= 1,
            let size = number(),
            let fileCount = number(),
            let smallerSize = number(),
            let smallerCount = number(),
            let childCount = number(), childCount <= UInt64(bytes.count - offset)
        else { return nil }
        var children: [DiskNode] = []
        children.reserveCapacity(Int(childCount))
        for _ in 0..<childCount {
            guard let child = node(depth: depth + 1) else { return nil }
            children.append(child)
        }
        return DiskNode(
            name: name,
            kind: kind == 1 ? .directory : .file,
            size: Int64(bitPattern: size),
            fileCount: Int(truncatingIfNeeded: fileCount),
            children: children,
            smallerSize: Int64(bitPattern: smallerSize),
            smallerCount: Int(truncatingIfNeeded: smallerCount)
        )
    }
}
