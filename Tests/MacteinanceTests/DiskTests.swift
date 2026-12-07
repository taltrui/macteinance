import Foundation
import Testing
@testable import MacteinanceCore

@Suite struct DiskScannerTests {
    @Test func totalsMatchAllocatedBlocksWithoutFollowingLinks() async throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }
        try sandbox.file("a/big.bin", bytes: 3 * megabyte)
        try sandbox.file("a/small.txt", bytes: 10)
        try sandbox.file("b/c/mid.bin", bytes: 2 * megabyte)
        try sandbox.directory("b/empty")
        try FileManager.default.linkItem(at: sandbox.path("a/big.bin"), to: sandbox.path("b/hard.bin"))
        try FileManager.default.createSymbolicLink(at: sandbox.path("link"), withDestinationURL: sandbox.path("a"))

        let progress = ScanProgress()
        let root = await DiskScanner.scan(root: sandbox.url, progress: progress)

        #expect(root.size == allocatedBytes(under: sandbox.url))
        #expect(root.size >= Int64(5 * megabyte))
        #expect(root.size < Int64(6 * megabyte))
        #expect(root.fileCount == 5)
        #expect(progress.files == 5)
        #expect(progress.bytes == root.size)
    }

    @Test func smallItemsAreFoldedIntoTheirParent() async throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }
        try sandbox.file("a/big.bin", bytes: 3 * megabyte)
        try sandbox.file("a/small.txt", bytes: 10)
        try sandbox.file("b/c/mid.bin", bytes: 2 * megabyte)
        try sandbox.directory("b/empty")
        try sandbox.file("tiny/note.txt", bytes: 100)

        let progress = ScanProgress()
        let root = await DiskScanner.scan(root: sandbox.url, minimumNodeSize: Int64(megabyte), progress: progress)

        #expect(root.children.map(\.name) == ["a", "b"])
        #expect(root.smallerCount == 1)
        #expect(root.smallerSize == allocatedBytes(under: sandbox.path("tiny")))
        #expect(progress.topLevelItems.finished.map(\.name).sorted() == ["a", "b"])
        #expect(progress.topLevelItems.scanning.isEmpty)

        let a = try #require(root.children.first)
        #expect(a.children.map(\.name) == ["big.bin"])
        #expect(a.children.first?.isDirectory == false)
        #expect(a.smallerCount == 1)
        #expect(a.size == a.children[0].size + a.smallerSize)

        let b = try #require(root.children.last)
        #expect(b.children.map(\.name) == ["c"])
        #expect(b.smallerCount == 1)
        #expect(b.children.first?.children.map(\.name) == ["mid.bin"])
    }

    @Test func measureHandlesFilesAndDoesNotFollowSymlinks() async throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }
        let file = try sandbox.file("data/blob.bin", bytes: 2 * megabyte)
        try FileManager.default.createSymbolicLink(at: sandbox.path("shortcut"), withDestinationURL: sandbox.path("data"))

        #expect(await DiskScanner.measure(file).size == Int64(2 * megabyte))
        #expect(await DiskScanner.measure(sandbox.path("data")) == DiskMeasurement(size: Int64(2 * megabyte), fileCount: 1))
        #expect(await DiskScanner.measure(sandbox.path("shortcut")).size < 8192)
        #expect(await DiskScanner.measure(sandbox.path("missing")) == DiskMeasurement(size: 0, fileCount: 0))
    }

    @Test func unreadableDirectoriesAreCountedAndSkipped() async throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }
        try sandbox.file("open/data.bin", bytes: megabyte)
        try sandbox.file("locked/secret.bin", bytes: megabyte)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: sandbox.path("locked").path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: sandbox.path("locked").path) }

        let progress = ScanProgress()
        let root = await DiskScanner.scan(root: sandbox.url, progress: progress)

        #expect(root.size == Int64(megabyte))
        #expect(progress.unreadable == 1)
    }

    @Test func manyEntriesAcrossSeveralBulkReads() async throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }
        for index in 0..<3000 {
            try sandbox.file("many/file-with-a-reasonably-long-name-\(index).txt", bytes: 1)
        }
        let root = await DiskScanner.scan(root: sandbox.url)
        #expect(root.fileCount == 3000)
        #expect(root.size == allocatedBytes(under: sandbox.url))
    }

    @Test func aFolderThatBlocksHoldsBackOnlyItsOwnSubtree() async throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }
        for index in 0..<24 {
            try sandbox.file("guarded/item-\(index)/data.bin", bytes: megabyte)
        }
        try sandbox.file("guarded/direct.bin", bytes: 3 * megabyte)
        try sandbox.file("free/nested/data.bin", bytes: 2 * megabyte)
        try sandbox.file("loose.bin", bytes: megabyte)

        let gate = OpenGate()
        let progress = ScanProgress()
        let finished: @Sendable () -> [String] = { progress.topLevelItems.finished.map(\.name).sorted() }
        let scan = Task {
            await DiskScanner.scan(
                path: sandbox.url.path,
                minimumNodeSize: Int64(megabyte),
                progress: progress,
                opener: { path, flags in
                    if path.contains("/guarded/") { gate.hold() }
                    return open(path, flags)
                }
            )
        }

        #expect(await eventually { finished() == ["free", "loose.bin"] && gate.held == 1 })
        try await Task.sleep(for: .milliseconds(100))
        #expect(finished() == ["free", "loose.bin"])
        #expect(progress.topLevelItems.scanning == [ScanBranch(name: "guarded", bytes: Int64(3 * megabyte))])
        #expect(progress.files == 3)
        #expect(gate.peak == 1)

        gate.release()
        let root = await scan.value
        #expect(root.fileCount == 27)
        #expect(root.size == allocatedBytes(under: sandbox.url))
        #expect(progress.unreadable == 0)
        #expect(finished() == ["free", "guarded", "loose.bin"])
        #expect(progress.topLevelItems.scanning.isEmpty)
    }

    @Test func aCancelledScanReportsNoPartlyScannedFolderAsFinished() async throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }
        for index in 0..<4 {
            try sandbox.file("guarded/item-\(index)/data.bin", bytes: megabyte)
        }
        try sandbox.file("guarded/direct.bin", bytes: 3 * megabyte)
        try sandbox.file("free/data.bin", bytes: 2 * megabyte)

        let gate = OpenGate()
        let progress = ScanProgress()
        let finished: @Sendable () -> [String] = { progress.topLevelItems.finished.map(\.name).sorted() }
        let scan = Task {
            await DiskScanner.scan(
                path: sandbox.url.path,
                minimumNodeSize: Int64(megabyte),
                progress: progress,
                opener: { path, flags in
                    if path.contains("/guarded/") { gate.hold() }
                    return open(path, flags)
                }
            )
        }

        #expect(await eventually { finished() == ["free"] && gate.held == 1 })
        scan.cancel()
        gate.release()
        _ = await scan.value
        #expect(finished() == ["free"])
        #expect(progress.topLevelItems.scanning.isEmpty)
    }

    @Test func blockedFoldersLeaveOtherAsyncWorkRunning() async throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }
        let width = ProcessInfo.processInfo.activeProcessorCount
        for outer in 0..<width {
            for inner in 0..<3 {
                try sandbox.file("outer-\(outer)/inner-\(inner)/guarded/data.bin", bytes: 1024)
            }
        }

        let gate = OpenGate()
        let scan = Task {
            await DiskScanner.scan(
                path: sandbox.url.path,
                minimumNodeSize: Int64(megabyte),
                progress: ScanProgress(),
                opener: { path, flags in
                    if path.hasSuffix("/guarded") { gate.hold() }
                    return open(path, flags)
                }
            )
        }

        #expect(await eventually { gate.held >= width })
        #expect(await Task.detached { 6 * 7 }.value == 42)
        #expect(!gate.isReleased)

        gate.release()
        #expect(await scan.value.fileCount == width * 3)
    }

    @Test func removingADescendantUpdatesEveryAncestor() async throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }
        try sandbox.file("a/deep/big.bin", bytes: 3 * megabyte)
        try sandbox.file("a/other.bin", bytes: megabyte)
        try sandbox.file("b/mid.bin", bytes: 2 * megabyte)

        let root = await DiskScanner.scan(root: sandbox.url)
        let a = try #require(root.children.first { $0.name == "a" })
        let deep = try #require(a.children.first { $0.name == "deep" })

        let updated = root.removing([a, deep][...])
        #expect(updated.size == root.size - deep.size)
        #expect(updated.fileCount == root.fileCount - 1)
        #expect(updated.children.map(\.name) == ["b", "a"])
        #expect(updated.children.last?.children.map(\.name) == ["other.bin"])

        let withoutA = root.removing([a][...])
        #expect(withoutA.children.map(\.name) == ["b"])
        #expect(withoutA.size == Int64(2 * megabyte))
    }
}

final class OpenGate: @unchecked Sendable {
    private let condition = NSCondition()
    private var released = false
    private var waiting = 0
    private var mostWaiting = 0

    init(timeout: TimeInterval = 30) {
        Thread.detachNewThread {
            Thread.sleep(forTimeInterval: timeout)
            self.release()
        }
    }

    func hold() {
        condition.lock()
        defer { condition.unlock() }
        guard !released else { return }
        waiting += 1
        mostWaiting = max(mostWaiting, waiting)
        while !released { condition.wait() }
        waiting -= 1
    }

    func release() {
        condition.lock()
        released = true
        condition.broadcast()
        condition.unlock()
    }

    var held: Int { condition.withLock { waiting } }
    var peak: Int { condition.withLock { mostWaiting } }
    var isReleased: Bool { condition.withLock { released } }
}

func eventually(
    within limit: Duration = .seconds(20),
    isolation: isolated (any Actor)? = #isolation,
    _ condition: () -> Bool
) async -> Bool {
    let deadline = ContinuousClock.now + limit
    while !condition() {
        guard ContinuousClock.now < deadline else { return false }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return true
}

@Suite struct TreemapTests {
    @Test func cellsTileTheBoundsInProportionToWeight() {
        let weights: [Double] = [6, 6, 4, 3, 2, 2, 1]
        let bounds = TreemapRect(x: 10, y: 20, width: 600, height: 400)
        let rects = Treemap.layout(weights: weights, in: bounds)
        let total = weights.reduce(0, +)

        #expect(rects.count == weights.count)
        for (rect, weight) in zip(rects, weights) {
            #expect(abs(rect.area - bounds.area * weight / total) < 0.001)
            #expect(rect.x >= bounds.x - 0.001)
            #expect(rect.y >= bounds.y - 0.001)
            #expect(rect.x + rect.width <= bounds.x + bounds.width + 0.001)
            #expect(rect.y + rect.height <= bounds.y + bounds.height + 0.001)
        }
        for first in rects.indices {
            for second in rects.indices where second > first {
                let overlapWidth = min(rects[first].x + rects[first].width, rects[second].x + rects[second].width)
                    - max(rects[first].x, rects[second].x)
                let overlapHeight = min(rects[first].y + rects[first].height, rects[second].y + rects[second].height)
                    - max(rects[first].y, rects[second].y)
                #expect(overlapWidth < 0.001 || overlapHeight < 0.001)
            }
        }
    }

    @Test func nonPositiveWeightsGetEmptyCellsAndKeepTheirPosition() {
        let rects = Treemap.layout(weights: [0, 5, -1, 5], in: TreemapRect(x: 0, y: 0, width: 100, height: 50))
        #expect(rects[0] == .zero)
        #expect(rects[2] == .zero)
        #expect(abs(rects[1].area - 2500) < 0.001)
        #expect(abs(rects[3].area - 2500) < 0.001)
        #expect(Treemap.layout(weights: [], in: TreemapRect(x: 0, y: 0, width: 100, height: 50)).isEmpty)
        #expect(Treemap.layout(weights: [1], in: .zero) == [.zero])
    }
}
