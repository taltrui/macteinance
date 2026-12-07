import Foundation
import Testing
@testable import MacteinanceCore

@Suite struct SafeDeleterTests {
    let home = URL(fileURLWithPath: "/Users/someone")

    @Test func acceptsDirectChildrenOfACleanupRoot() throws {
        let caches = home.appendingPathComponent("Library/Caches")
        try SafeDeleter.validate(caches.appendingPathComponent("com.example.app"), roots: [caches], home: home)
        try SafeDeleter.validate(home.appendingPathComponent(".Trash/old.zip"), roots: [home.appendingPathComponent(".Trash")], home: home)
    }

    @Test func rejectsAnythingThatIsNotADirectChild() {
        let caches = home.appendingPathComponent("Library/Caches")
        let outside = [
            caches,
            caches.appendingPathComponent("app/nested"),
            caches.appendingPathComponent("../Preferences"),
            caches.appendingPathComponent("app/../../Preferences/com.example.plist"),
            home.appendingPathComponent("Documents/report.pdf"),
            URL(fileURLWithPath: "/etc/hosts"),
        ]
        for url in outside {
            #expect(throws: SafeDeleterError.self) {
                try SafeDeleter.validate(url, roots: [caches], home: home)
            }
        }
    }

    @Test func rejectsRootsOutsideHomeAndProtectedFolders() {
        let system = URL(fileURLWithPath: "/Library/Caches")
        #expect(throws: SafeDeleterError.rootOutsideHome("/Library/Caches")) {
            try SafeDeleter.validate(system.appendingPathComponent("x"), roots: [system], home: home)
        }
        for name in ["Library", "Documents", "Desktop", "Downloads"] {
            let root = home.appendingPathComponent(name)
            #expect(throws: SafeDeleterError.protectedRoot(root.path)) {
                try SafeDeleter.validate(root.appendingPathComponent("x"), roots: [root], home: home)
            }
        }
        #expect(throws: SafeDeleterError.self) {
            try SafeDeleter.validate(home.appendingPathComponent("Library"), roots: [home], home: home)
        }
    }

    @Test func removingASymlinkLeavesItsTargetIntact() throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }
        try sandbox.file("precious/keep.txt", bytes: 10)
        let root = try sandbox.directory("home/Library/Caches")
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("link"), withDestinationURL: sandbox.path("precious"))

        try SafeDeleter.remove(root.appendingPathComponent("link"), roots: [root], home: sandbox.path("home"))

        #expect(!sandbox.exists("home/Library/Caches/link"))
        #expect(sandbox.exists("precious/keep.txt"))
    }
}

@Suite struct CleanupFlowTests {
    private func makeHome(_ sandbox: Sandbox) throws -> URL {
        try sandbox.file("home/Library/Caches/com.example.app/data.bin", bytes: 2 * megabyte)
        try sandbox.file("home/Library/Caches/com.example.small/data.bin", bytes: megabyte)
        try sandbox.file("home/Library/Caches/Homebrew/bottle.tar.gz", bytes: megabyte)
        try sandbox.directory("home/Library/Caches/com.example.empty")
        try sandbox.file("home/Library/Logs/app.log", bytes: megabyte)
        try sandbox.file("home/Library/Developer/Xcode/DerivedData/App-abc/Build/out.o", bytes: 3 * megabyte)
        try sandbox.file("home/.Trash/deleted.zip", bytes: megabyte)
        try sandbox.file("home/.npm/_cacache/content-v2/blob", bytes: megabyte)
        try sandbox.file("home/Documents/keep.txt", bytes: megabyte)
        return sandbox.path("home")
    }

    @Test func scanReportsOnlyLocationsThatExistWithMeasuredEntries() async throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }
        let home = try makeHome(sandbox)

        let results = await CleanupScanner.scan(home: home, environment: noTools)
        let byID = Dictionary(uniqueKeysWithValues: results.map { ($0.id, $0) })

        #expect(Set(byID.keys) == ["app-caches", "logs", "trash", "xcode-derived-data", "npm"])
        #expect(byID["app-caches"]?.entries.map(\.name) == ["com.example.app", "com.example.small"])
        #expect(byID["app-caches"]?.estimatedSize == Int64(3 * megabyte))
        #expect(byID["xcode-derived-data"]?.entries.map(\.name) == ["App-abc"])
        #expect(byID["xcode-derived-data"]?.estimatedSize == Int64(3 * megabyte))
        #expect(byID["trash"]?.target.safety == .review)
        #expect(byID["app-caches"]?.target.safety == .safe)
        #expect(results.allSatisfy { !$0.needsFullDiskAccess })
    }

    @Test func runDeletesSelectedEntriesAndKeepsEverythingElse() async throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }
        let home = try makeHome(sandbox)
        let results = await CleanupScanner.scan(home: home, environment: noTools)
        let caches = try #require(results.first { $0.id == "app-caches" })
        let derived = try #require(results.first { $0.id == "xcode-derived-data" })

        let outcome = await CleanupRunner.run(
            [
                CleanupRequest(target: caches.target, entries: [caches.entries[0]], estimatedSize: nil),
                CleanupRequest(target: derived.target, entries: derived.entries, estimatedSize: nil),
            ],
            home: home,
            environment: noTools
        )

        #expect(outcome.freedBytes == Int64(5 * megabyte))
        #expect(outcome.removedCount == 2)
        #expect(outcome.failures.isEmpty)
        #expect(!sandbox.exists("home/Library/Caches/com.example.app"))
        #expect(!sandbox.exists("home/Library/Developer/Xcode/DerivedData/App-abc"))
        #expect(sandbox.exists("home/Library/Developer/Xcode/DerivedData"))
        #expect(sandbox.exists("home/Library/Caches/com.example.small/data.bin"))
        #expect(sandbox.exists("home/Library/Caches/Homebrew/bottle.tar.gz"))
        #expect(sandbox.exists("home/.Trash/deleted.zip"))
        #expect(sandbox.exists("home/Documents/keep.txt"))
    }

    @Test func runReportsEntriesItRefusesOrFailsToDelete() async throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }
        let home = try makeHome(sandbox)
        let results = await CleanupScanner.scan(home: home, environment: noTools)
        let logs = try #require(results.first { $0.id == "logs" })
        let foreign = CleanupEntry(url: home.appendingPathComponent("Documents/keep.txt"), size: Int64(megabyte))
        let vanished = CleanupEntry(url: home.appendingPathComponent("Library/Logs/gone.log"), size: 1)

        let outcome = await CleanupRunner.run(
            [CleanupRequest(target: logs.target, entries: [foreign, vanished] + logs.entries, estimatedSize: nil)],
            home: home,
            environment: noTools
        )

        #expect(outcome.failures.map(\.subject) == [foreign.url.path, vanished.url.path])
        #expect(outcome.freedBytes == Int64(megabyte))
        #expect(sandbox.exists("home/Documents/keep.txt"))
        #expect(!sandbox.exists("home/Library/Logs/app.log"))
    }

    @Test func commandTargetsAreHiddenWhenTheirToolIsMissing() async throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }
        try sandbox.directory("home")
        #expect(await CleanupScanner.scan(home: sandbox.path("home"), environment: noTools).isEmpty)
    }
}

@Suite struct ByteSizeParserTests {
    @Test func parsesBinaryAndDecimalUnits() {
        #expect(ByteSizeParser.parse("407.8MB", base: 1024) == 427_609_292)
        #expect(ByteSizeParser.parse("1.5GB (50%)", base: 1000) == 1_500_000_000)
        #expect(ByteSizeParser.parse("12kB", base: 1000) == 12_000)
        #expect(ByteSizeParser.parse("0B", base: 1000) == 0)
        #expect(ByteSizeParser.parse("3,5 GB", base: 1000) == 3_500_000_000)
        #expect(ByteSizeParser.parse("plenty", base: 1000) == nil)
    }

    @Test func readsTheHomebrewDryRunSummary() {
        let output = """
        Would remove: /opt/homebrew/Library/Homebrew/vendor/portable-ruby/4.0.7 (1,707 files, 34.6MB)
        ==> This operation would free approximately 407.8MB of disk space.
        """
        #expect(ByteSizeParser.homebrewEstimate(from: output) == 427_609_292)
        #expect(ByteSizeParser.homebrewEstimate(from: "") == 0)
    }

    @Test func readsTheDockerBuildCacheRow() {
        let output = """
        {"Active":"2","Reclaimable":"3.2GB (80%)","Size":"4GB","TotalCount":"9","Type":"Images"}
        {"Active":"0","Reclaimable":"1.25GB","Size":"1.25GB","TotalCount":"40","Type":"Build Cache"}
        """
        #expect(ByteSizeParser.dockerBuildCacheEstimate(from: output) == 1_250_000_000)
        #expect(ByteSizeParser.dockerBuildCacheEstimate(from: "Cannot connect to the Docker daemon") == nil)
    }
}
