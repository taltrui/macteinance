import Foundation
import Testing
@testable import MacteinanceCore

private func outline(_ node: DiskNode, indent: String = "") -> String {
    let line = "\(indent)\(node.name)|\(node.isDirectory)|\(node.size)|\(node.fileCount)|\(node.smallerSize)|\(node.smallerCount)\n"
    return node.children.reduce(line) { $0 + outline($1, indent: indent + " ") }
}

private let gigabyte: Int64 = 1 << 30

private let sample = DiskSnapshot(
    rootPath: "/Users/someone",
    date: Date(timeIntervalSinceReferenceDate: 792_345_678.125),
    seconds: 95.25,
    unreadable: 3,
    root: DiskNode(
        name: "/Users/someone",
        kind: .directory,
        size: 9_000_000_000_123,
        fileCount: 25_000_000,
        children: [
            DiskNode(
                name: "Workspace",
                kind: .directory,
                size: 7 * gigabyte,
                fileCount: 12,
                children: [
                    DiskNode(name: "pel\u{00ED}cula \u{65E5}\u{672C}.mov", kind: .file, size: 5 * gigabyte, fileCount: 1),
                    DiskNode(
                        name: "repo",
                        kind: .directory,
                        size: 2 * gigabyte,
                        fileCount: 11,
                        children: [DiskNode(name: "pack.bin", kind: .file, size: 2 * gigabyte, fileCount: 1)],
                        smallerSize: 0,
                        smallerCount: 10
                    ),
                ],
                smallerSize: 4096,
                smallerCount: 3
            ),
            DiskNode(name: "disk.img", kind: .file, size: 1 << 20, fileCount: 1),
        ],
        smallerSize: 123,
        smallerCount: 7
    )
)

@Suite struct DiskSnapshotTests {
    @Test func encodingRoundTripsEveryField() throws {
        let decoded = try #require(DiskSnapshot(encoded: sample.encoded()))
        #expect(decoded.rootPath == sample.rootPath)
        #expect(decoded.date == sample.date)
        #expect(decoded.seconds == sample.seconds)
        #expect(decoded.unreadable == sample.unreadable)
        #expect(outline(decoded.root) == outline(sample.root))
    }

    @Test func damagedDataIsRejected() {
        let data = sample.encoded()
        let accepted = (0..<data.count).filter { DiskSnapshot(encoded: data.prefix($0)) != nil }
        #expect(accepted.isEmpty)
        #expect(DiskSnapshot(encoded: data + [0]) == nil)
        var otherFormat = data
        otherFormat[0] ^= 0xFF
        #expect(DiskSnapshot(encoded: otherFormat) == nil)
    }

    @Test func savedSnapshotsLoadOnlyForTheSameRoot() async throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }
        try sandbox.file("data/a/big.bin", bytes: 3 * megabyte)
        try sandbox.file("data/a/small.txt", bytes: 10)
        try sandbox.file("data/b/c/mid.bin", bytes: 2 * megabyte)
        let scanned = await DiskScanner.scan(root: sandbox.path("data"))
        let snapshot = DiskSnapshot(rootPath: sandbox.path("data").path, date: .now, seconds: 1.5, unreadable: 0, root: scanned)
        let file = sandbox.path("store/nested/disk.scan")

        try snapshot.save(to: file)
        let loaded = try #require(DiskSnapshot.load(from: file, rootPath: snapshot.rootPath))
        #expect(outline(loaded.root) == outline(scanned))
        #expect(loaded.date == snapshot.date)
        #expect(loaded.size(ofPath: sandbox.path("data/b/c").path) == Int64(2 * megabyte))

        #expect(DiskSnapshot.load(from: file, rootPath: sandbox.path("other").path) == nil)
        #expect(DiskSnapshot.load(from: sandbox.path("store/missing.scan"), rootPath: snapshot.rootPath) == nil)
        try Data("not a snapshot".utf8).write(to: file)
        #expect(DiskSnapshot.load(from: file, rootPath: snapshot.rootPath) == nil)
    }

    @Test func pathsResolveOnlyToNodesInsideTheScannedRoot() {
        #expect(sample.size(ofPath: "/Users/someone/Workspace/repo") == 2 * gigabyte)
        #expect(sample.size(ofPath: "/Users/someone/disk.img") == 1 << 20)
        #expect(sample.size(ofPath: "/Users/someone/Workspace/missing") == nil)
        #expect(sample.size(ofPath: "/Users/someone/Workspace/repo/pack.bin/deeper") == nil)
        #expect(sample.size(ofPath: "/Users/someone") == nil)
        #expect(sample.size(ofPath: "/Users/someone-else/Workspace") == nil)
        #expect(sample.size(ofPath: "/Volumes/Other/Workspace") == nil)

        let volume = DiskSnapshot(
            rootPath: DiskSnapshot.dataVolumePath,
            date: .now,
            seconds: 0,
            unreadable: 0,
            root: DiskNode(
                name: DiskSnapshot.dataVolumePath,
                kind: .directory,
                size: 10,
                fileCount: 1,
                children: [DiskNode(name: "Users", kind: .directory, size: 10, fileCount: 1)]
            )
        )
        #expect(volume.size(ofPath: "/Users") == 10)
        #expect(volume.size(ofPath: "/Applications") == nil)
    }

    @Test func entryPathsResolveThroughLinkedFoldersWithoutFollowingTheEntryItself() throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }
        try sandbox.file("real/cache/blob.bin", bytes: 16)
        try FileManager.default.createSymbolicLink(at: sandbox.path("alias"), withDestinationURL: sandbox.path("real"))
        try FileManager.default.createSymbolicLink(at: sandbox.path("real/pointer"), withDestinationURL: sandbox.path("real/cache"))
        let real = sandbox.path("real").path

        #expect(DiskSnapshot.realPath(of: sandbox.path("alias").path) == real)
        #expect(DiskSnapshot.realPath(ofEntry: sandbox.path("alias/cache/blob.bin").path) == real + "/cache/blob.bin")
        #expect(DiskSnapshot.realPath(ofEntry: sandbox.path("alias/cache/deleted").path) == real + "/cache/deleted")
        #expect(DiskSnapshot.realPath(ofEntry: sandbox.path("alias/pointer").path) == real + "/pointer")
    }

    @Test func removingPathsShrinksEveryAncestorAndIgnoresUnknownPaths() throws {
        let updated = try #require(sample.removing(paths: [
            "/Users/someone/Workspace/repo",
            "/Users/someone/Workspace/repo/pack.bin",
            "/Users/someone/Workspace/gone",
            "/tmp/unrelated",
        ]))
        #expect(updated.size(ofPath: "/Users/someone/Workspace") == 5 * gigabyte)
        #expect(updated.size(ofPath: "/Users/someone/Workspace/repo") == nil)
        #expect(updated.root.size == sample.root.size - 2 * gigabyte)
        #expect(updated.root.fileCount == sample.root.fileCount - 11)
        #expect(updated.root.children.map(\.name) == ["Workspace", "disk.img"])
        #expect(updated.date == sample.date)
        #expect(updated.rootPath == sample.rootPath)

        #expect(sample.removing(paths: ["/tmp/unrelated", "/Users/someone/nothing"]) == nil)
        #expect(sample.removing(paths: []) == nil)
    }
}
