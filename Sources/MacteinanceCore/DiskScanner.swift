import Darwin
import Foundation
import Synchronization

public struct ScanBranch: Sendable, Equatable {
    public let name: String
    public let bytes: Int64

    public init(name: String, bytes: Int64) {
        self.name = name
        self.bytes = bytes
    }
}

private final class BranchCounter: Sendable {
    let name: String
    let bytes = Atomic<Int64>(0)

    init(name: String) {
        self.name = name
    }
}

public final class ScanProgress: Sendable {
    private struct TopLevel {
        var finished: [DiskNode] = []
        var scanning: [BranchCounter] = []
    }

    private let fileCount = Atomic<Int>(0)
    private let byteCount = Atomic<Int64>(0)
    private let unreadableCount = Atomic<Int>(0)
    private let topLevel = Mutex(TopLevel())

    public init() {}

    public var files: Int { fileCount.load(ordering: .relaxed) }
    public var bytes: Int64 { byteCount.load(ordering: .relaxed) }
    public var unreadable: Int { unreadableCount.load(ordering: .relaxed) }

    public var topLevelItems: (finished: [DiskNode], scanning: [ScanBranch]) {
        topLevel.withLock { state in
            (
                state.finished,
                state.scanning.map { ScanBranch(name: $0.name, bytes: $0.bytes.load(ordering: .relaxed)) }
            )
        }
    }

    func record(files: Int, bytes: Int64) {
        fileCount.add(files, ordering: .relaxed)
        byteCount.add(bytes, ordering: .relaxed)
    }

    func recordUnreadable() {
        unreadableCount.add(1, ordering: .relaxed)
    }

    fileprivate func begin(_ name: String) -> BranchCounter {
        let branch = BranchCounter(name: name)
        topLevel.withLock { $0.scanning.append(branch) }
        return branch
    }

    fileprivate func finish(_ branch: BranchCounter, node: DiskNode?) {
        topLevel.withLock { state in
            state.scanning.removeAll { $0 === branch }
            if let node { state.finished.append(node) }
        }
    }

    fileprivate func finish(_ files: [DiskNode]) {
        guard !files.isEmpty else { return }
        topLevel.withLock { $0.finished.append(contentsOf: files) }
    }
}

typealias DirectoryOpener = @Sendable (String, Int32) -> Int32

private final class ScanThreadPool: TaskExecutor, @unchecked Sendable {
    static let shared = ScanThreadPool(threadCount: ProcessInfo.processInfo.activeProcessorCount + 4)

    private let condition = NSCondition()
    private var jobs: [UnownedJob] = []

    private init(threadCount: Int) {
        var limit = rlimit()
        if getrlimit(RLIMIT_NOFILE, &limit) == 0, limit.rlim_cur < ScanContext.descriptorLimit {
            limit.rlim_cur = min(ScanContext.descriptorLimit, limit.rlim_max)
            setrlimit(RLIMIT_NOFILE, &limit)
        }
        for index in 0..<threadCount {
            let thread = Thread { self.work() }
            thread.name = "Macteinance scan \(index)"
            thread.qualityOfService = .userInitiated
            thread.stackSize = 1 << 20
            thread.start()
        }
    }

    func enqueue(_ job: consuming ExecutorJob) {
        let job = UnownedJob(job)
        condition.lock()
        jobs.append(job)
        condition.signal()
        condition.unlock()
    }

    private func work() -> Never {
        while true {
            condition.lock()
            while jobs.isEmpty { condition.wait() }
            let job = jobs.removeLast()
            condition.unlock()
            job.runSynchronously(on: asUnownedTaskExecutor())
        }
    }
}

private final class HardLinkRegistry: Sendable {
    private final class Shard: Sendable {
        let seen = Mutex<Set<UInt64>>([])
    }

    private let shards = (0..<64).map { _ in Shard() }

    func claim(_ fileID: UInt64) -> Bool {
        shards[Int(truncatingIfNeeded: fileID & 63)].seen.withLock { $0.insert(fileID).inserted }
    }
}

private final class ScanContext: Sendable {
    static let maximumChildren = 2000
    static let parallelDepth = 8
    static let bufferSize = 128 * 1024
    static let maximumOpenChildren = 16
    static let descriptorLimit: rlim_t = 8192

    let device: dev_t
    let minimumNodeSize: Int64
    let progress: ScanProgress
    let opener: DirectoryOpener
    let hardLinks: HardLinkRegistry
    let branch: BranchCounter?

    init(
        device: dev_t,
        minimumNodeSize: Int64,
        progress: ScanProgress,
        opener: @escaping DirectoryOpener,
        hardLinks: HardLinkRegistry = HardLinkRegistry(),
        branch: BranchCounter? = nil
    ) {
        self.device = device
        self.minimumNodeSize = minimumNodeSize
        self.progress = progress
        self.opener = opener
        self.hardLinks = hardLinks
        self.branch = branch
    }

    func entering(_ branch: BranchCounter) -> ScanContext {
        ScanContext(
            device: device,
            minimumNodeSize: minimumNodeSize,
            progress: progress,
            opener: opener,
            hardLinks: hardLinks,
            branch: branch
        )
    }

    func record(files: Int, bytes: Int64) {
        progress.record(files: files, bytes: bytes)
        branch?.bytes.add(bytes, ordering: .relaxed)
    }
}

private enum Attribute {
    static let name: UInt32 = 0x0000_0001
    static let objectType: UInt32 = 0x0000_0008
    static let flags: UInt32 = 0x0004_0000
    static let fileID: UInt32 = 0x0200_0000
    static let error: UInt32 = 0x2000_0000
    static let returnedAttributes: UInt32 = 0x8000_0000
    static let fileLinkCount: UInt32 = 0x0000_0001
    static let fileAllocatedSize: UInt32 = 0x0000_0004
    static let directoryObjectType: UInt32 = 2
    static let datalessFlag: UInt32 = 0x4000_0000
}

private struct Listing {
    var fileBytes: Int64 = 0
    var fileCount = 0
    var largeFiles: [DiskNode] = []
    var smallBytes: Int64 = 0
    var smallCount = 0
    var subdirectories: [String] = []
}

private struct Subtree: Sendable {
    var size: Int64 = 0
    var fileCount = 0
    var node: DiskNode?
}

private struct SubtreeBuilder {
    var size: Int64
    var fileCount: Int
    var children: [DiskNode]
    var smallerSize: Int64
    var smallerCount: Int

    init(_ listing: Listing) {
        size = listing.fileBytes
        fileCount = listing.fileCount
        children = listing.largeFiles
        smallerSize = listing.smallBytes
        smallerCount = listing.smallCount
    }

    mutating func add(_ subtree: Subtree) {
        size += subtree.size
        fileCount += subtree.fileCount
        if let node = subtree.node {
            children.append(node)
        } else {
            smallerSize += subtree.size
            smallerCount += 1
        }
    }

    func build(name: String, minimumNodeSize: Int64, force: Bool) -> Subtree {
        guard force || size >= minimumNodeSize else { return Subtree(size: size, fileCount: fileCount, node: nil) }
        var kept = children.sorted { $0.size > $1.size }
        var smallerSize = smallerSize
        var smallerCount = smallerCount
        if kept.count > ScanContext.maximumChildren {
            for extra in kept[ScanContext.maximumChildren...] {
                smallerSize += extra.size
                smallerCount += 1
            }
            kept.removeSubrange(ScanContext.maximumChildren...)
        }
        let node = DiskNode(
            name: name,
            kind: .directory,
            size: size,
            fileCount: fileCount,
            children: kept,
            smallerSize: smallerSize,
            smallerCount: smallerCount
        )
        return Subtree(size: size, fileCount: fileCount, node: node)
    }
}

private func openDirectory(_ path: String, context: ScanContext) -> Int32? {
    let descriptor = context.opener(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard descriptor >= 0 else {
        context.progress.recordUnreadable()
        return nil
    }
    var info = stat()
    guard fstat(descriptor, &info) == 0, info.st_dev == context.device else {
        close(descriptor)
        return nil
    }
    return descriptor
}

private func readDirectory(descriptor: Int32, buffer: UnsafeMutableRawPointer, context: ScanContext) -> Listing {
    defer { close(descriptor) }

    var request = attrlist()
    request.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
    request.commonattr = Attribute.returnedAttributes | Attribute.error | Attribute.name
        | Attribute.objectType | Attribute.flags | Attribute.fileID
    request.fileattr = Attribute.fileLinkCount | Attribute.fileAllocatedSize

    var listing = Listing()
    while true {
        let count = getattrlistbulk(descriptor, &request, buffer, ScanContext.bufferSize, 0)
        if count <= 0 { break }
        var entry = UnsafeRawPointer(buffer)
        for _ in 0..<count {
            let length = Int(entry.loadUnaligned(as: UInt32.self))
            var field = entry + MemoryLayout<UInt32>.size
            let returned = field.loadUnaligned(as: attribute_set_t.self)
            field += MemoryLayout<attribute_set_t>.size

            var entryError: UInt32 = 0
            if returned.commonattr & Attribute.error != 0 {
                entryError = field.loadUnaligned(as: UInt32.self)
                field += MemoryLayout<UInt32>.size
            }
            var name: UnsafeRawBufferPointer?
            if returned.commonattr & Attribute.name != 0 {
                let reference = field.loadUnaligned(as: attrreference_t.self)
                name = UnsafeRawBufferPointer(
                    start: field + Int(reference.attr_dataoffset),
                    count: max(0, Int(reference.attr_length) - 1)
                )
                field += MemoryLayout<attrreference_t>.size
            }
            var objectType: UInt32 = 0
            if returned.commonattr & Attribute.objectType != 0 {
                objectType = field.loadUnaligned(as: UInt32.self)
                field += MemoryLayout<UInt32>.size
            }
            var flags: UInt32 = 0
            if returned.commonattr & Attribute.flags != 0 {
                flags = field.loadUnaligned(as: UInt32.self)
                field += MemoryLayout<UInt32>.size
            }
            var fileID: UInt64 = 0
            if returned.commonattr & Attribute.fileID != 0 {
                fileID = field.loadUnaligned(as: UInt64.self)
                field += MemoryLayout<UInt64>.size
            }

            if objectType == Attribute.directoryObjectType {
                if entryError != 0 {
                    context.progress.recordUnreadable()
                } else if flags & Attribute.datalessFlag == 0, let name {
                    listing.subdirectories.append(String(decoding: name, as: UTF8.self))
                }
            } else {
                var linkCount: UInt32 = 1
                if returned.fileattr & Attribute.fileLinkCount != 0 {
                    linkCount = field.loadUnaligned(as: UInt32.self)
                    field += MemoryLayout<UInt32>.size
                }
                var allocated: Int64 = 0
                if returned.fileattr & Attribute.fileAllocatedSize != 0 {
                    allocated = field.loadUnaligned(as: Int64.self)
                }
                if linkCount > 1, !context.hardLinks.claim(fileID) { allocated = 0 }
                listing.fileCount += 1
                listing.fileBytes += allocated
                if allocated >= context.minimumNodeSize, let name {
                    listing.largeFiles.append(DiskNode(
                        name: String(decoding: name, as: UTF8.self),
                        kind: .file,
                        size: allocated,
                        fileCount: 1
                    ))
                } else {
                    listing.smallBytes += allocated
                    listing.smallCount += 1
                }
            }
            entry += length
        }
    }
    context.record(files: listing.fileCount, bytes: listing.fileBytes)
    return listing
}

private func scanSerially(
    path: String,
    name: String,
    buffer: UnsafeMutableRawPointer,
    context: ScanContext
) -> Subtree {
    guard !Task.isCancelled, let descriptor = openDirectory(path, context: context) else { return Subtree() }
    let listing = readDirectory(descriptor: descriptor, buffer: buffer, context: context)
    var builder = SubtreeBuilder(listing)
    for subdirectory in listing.subdirectories {
        builder.add(scanSerially(path: path + "/" + subdirectory, name: subdirectory, buffer: buffer, context: context))
    }
    return builder.build(name: name, minimumNodeSize: context.minimumNodeSize, force: false)
}

private func scanConcurrently(
    descriptor: Int32,
    path: String,
    name: String,
    depth: Int,
    context: ScanContext
) async -> Subtree {
    guard !Task.isCancelled else {
        close(descriptor)
        return Subtree(node: depth == 0 ? emptyDirectory(name) : nil)
    }
    let buffer = UnsafeMutableRawPointer.allocate(byteCount: ScanContext.bufferSize, alignment: 16)
    let listing = readDirectory(descriptor: descriptor, buffer: buffer, context: context)
    var builder = SubtreeBuilder(listing)
    if depth >= ScanContext.parallelDepth {
        for subdirectory in listing.subdirectories {
            builder.add(scanSerially(path: path + "/" + subdirectory, name: subdirectory, buffer: buffer, context: context))
        }
        buffer.deallocate()
    } else {
        buffer.deallocate()
        if depth == 0 { context.progress.finish(listing.largeFiles) }
        await withTaskGroup(of: Subtree.self) { group in
            var inFlight = 0
            for subdirectory in listing.subdirectories {
                if inFlight == ScanContext.maximumOpenChildren, let subtree = await group.next() {
                    inFlight -= 1
                    builder.add(subtree)
                }
                guard !Task.isCancelled else { break }
                let childPath = path + "/" + subdirectory
                let branch = depth == 0 ? context.progress.begin(subdirectory) : nil
                guard let child = openDirectory(childPath, context: context) else {
                    if let branch { context.progress.finish(branch, node: nil) }
                    continue
                }
                let childContext = branch.map(context.entering) ?? context
                inFlight += 1
                group.addTask {
                    let subtree = await scanConcurrently(
                        descriptor: child,
                        path: childPath,
                        name: subdirectory,
                        depth: depth + 1,
                        context: childContext
                    )
                    if let branch { childContext.progress.finish(branch, node: Task.isCancelled ? nil : subtree.node) }
                    return subtree
                }
            }
            for await subtree in group { builder.add(subtree) }
        }
    }
    return builder.build(name: name, minimumNodeSize: context.minimumNodeSize, force: depth == 0)
}

private func emptyDirectory(_ name: String) -> DiskNode {
    DiskNode(name: name, kind: .directory, size: 0, fileCount: 0)
}

public enum DiskScanner {
    public static let defaultMinimumNodeSize: Int64 = 1 << 20

    public static func scan(
        root: URL,
        minimumNodeSize: Int64 = defaultMinimumNodeSize,
        progress: ScanProgress = ScanProgress()
    ) async -> DiskNode {
        await scan(path: root.resolvingSymlinksInPath().path, minimumNodeSize: minimumNodeSize, progress: progress)
    }

    public static func measure(_ url: URL) async -> DiskMeasurement {
        let node = await scan(path: url.path, minimumNodeSize: .max, progress: ScanProgress())
        return DiskMeasurement(size: node.size, fileCount: node.fileCount)
    }

    static func scan(
        path: String,
        minimumNodeSize: Int64,
        progress: ScanProgress,
        opener: @escaping DirectoryOpener = { open($0, $1) }
    ) async -> DiskNode {
        await withTaskExecutorPreference(ScanThreadPool.shared) {
            var info = stat()
            guard lstat(path, &info) == 0 else { return emptyDirectory(path) }
            guard info.st_mode & S_IFMT == S_IFDIR else {
                let size = Int64(info.st_blocks) * 512
                progress.record(files: 1, bytes: size)
                return DiskNode(name: path, kind: .file, size: size, fileCount: 1)
            }
            let context = ScanContext(
                device: info.st_dev,
                minimumNodeSize: minimumNodeSize,
                progress: progress,
                opener: opener
            )
            guard let descriptor = openDirectory(path, context: context) else { return emptyDirectory(path) }
            let subtree = await scanConcurrently(
                descriptor: descriptor,
                path: path,
                name: path,
                depth: 0,
                context: context
            )
            return subtree.node ?? emptyDirectory(path)
        }
    }
}
