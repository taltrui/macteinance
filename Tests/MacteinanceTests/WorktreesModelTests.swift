import Foundation
import Synchronization
import Testing
@testable import Macteinance
@testable import MacteinanceCore

private final class MeasureGate: Sendable {
    private struct State {
        var isOpen = false
        var waiters: [CheckedContinuation<Void, Never>] = []
        var started: [String] = []
    }

    static let sizes: [String: Int64] = ["wt-0": 10, "wt-1": 20, "wt-2": 30]

    private let state = Mutex(State())

    var started: [String] { state.withLock { $0.started } }

    func measure(_ url: URL) async -> Int64 {
        await withCheckedContinuation { continuation in
            let isOpen = state.withLock { state in
                state.started.append(url.lastPathComponent)
                if !state.isOpen { state.waiters.append(continuation) }
                return state.isOpen
            }
            if isOpen { continuation.resume() }
        }
        return Self.sizes[url.lastPathComponent] ?? -1
    }

    func open() {
        let waiters = state.withLock { state in
            state.isOpen = true
            defer { state.waiters = [] }
            return state.waiters
        }
        for waiter in waiters { waiter.resume() }
    }
}

@MainActor
@Suite struct WorktreesModelTests {
    private func linkedWorktrees(in sandbox: Sandbox, count: Int) async throws -> [String] {
        let repo = try sandbox.directory("app")
        try await git("init", "--quiet", "--initial-branch=main", in: repo)
        try sandbox.file("app/README.md", bytes: 16)
        try await git("add", ".", in: repo)
        try await git("commit", "--quiet", "-m", "initial", in: repo)
        var paths: [String] = []
        for index in 0..<count {
            let path = sandbox.path("wt-\(index)").path
            try await git("worktree", "add", "--quiet", "-b", "branch-\(index)", path, in: repo)
            paths.append(path)
        }
        return paths
    }

    @Test func rescanningDuringAMeasurementStillYieldsEverySize() async throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }
        let paths = try await linkedWorktrees(in: sandbox, count: 3)
        let gate = MeasureGate()
        let model = WorktreesModel(home: sandbox.url) { await gate.measure($0) }
        model.measureMissingSizes()
        model.scan()
        #expect(await eventually { gate.started.count == 2 })

        model.scan(remeasuring: true)
        #expect(await eventually { !model.isScanning })
        try await Task.sleep(for: .milliseconds(50))
        #expect(gate.started.count == 2)

        gate.open()
        #expect(await eventually { model.sizes.count == 3 })
        #expect(model.sizes == [paths[0]: 10, paths[1]: 20, paths[2]: 30])
        #expect(gate.started.sorted() == ["wt-0", "wt-1", "wt-2"])
        #expect(model.missingSizes == 0)
        #expect(model.totalSize == 60)
    }

    @Test func sizesComeFromTheDiskScanAndAreMeasuredOnlyOnRequest() async throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }
        let paths = try await linkedWorktrees(in: sandbox, count: 3)
        let gate = MeasureGate()
        gate.open()
        let model = WorktreesModel(home: sandbox.url) { await gate.measure($0) }
        var known: [String: KnownSize] = [paths[0]: .size(7), paths[1]: .pending]
        model.knownSize = { known[$0] ?? .unknown }
        model.scan()
        #expect(await eventually { model.hasScanned })
        try await Task.sleep(for: .milliseconds(50))
        #expect(model.sizes == [paths[0]: 7])
        #expect(gate.started.isEmpty)
        #expect(model.missingSizes == 2)
        #expect(model.totalSize == 7)

        model.measureMissingSizes()
        #expect(await eventually { model.sizes[paths[2]] != nil })
        #expect(model.sizes == [paths[0]: 7, paths[2]: 30])
        #expect(gate.started == ["wt-2"])

        known[paths[1]] = .size(9)
        model.resolveSizes()
        #expect(model.sizes == [paths[0]: 7, paths[1]: 9, paths[2]: 30])
        #expect(gate.started == ["wt-2"])
        #expect(model.missingSizes == 0)
    }

    @Test func aSizeFromTheDiskScanReplacesARunningMeasurement() async throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }
        let paths = try await linkedWorktrees(in: sandbox, count: 1)
        let gate = MeasureGate()
        let model = WorktreesModel(home: sandbox.url) { await gate.measure($0) }
        var known: [String: KnownSize] = [:]
        model.knownSize = { known[$0] ?? .unknown }
        model.measureMissingSizes()
        model.scan()
        #expect(await eventually { gate.started == ["wt-0"] })

        known[paths[0]] = .size(5)
        model.resolveSizes()
        gate.open()
        try await Task.sleep(for: .milliseconds(50))
        #expect(model.sizes == [paths[0]: 5])
    }

    @Test func deletingDetachesEveryCleanWorktreeAndFreesTheSpaceAfterwards() async throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }
        let paths = try await linkedWorktrees(in: sandbox, count: 6)
        try sandbox.file("wt-5/untracked.txt", bytes: 8)
        let model = WorktreesModel(home: sandbox.url) { _ in 0 }
        var forgotten: [String] = []
        var spaceFreed = 0
        model.onDiskChanged = { forgotten = $0 }
        model.onSpaceFreed = { spaceFreed += 1 }
        model.scan()
        #expect(await eventually { model.hasScanned && !model.isScanning })
        model.selection = Set(paths)

        model.delete(model.allLinked, force: false)

        #expect(model.isDeleting)
        #expect(model.deletionsTotal == 6)
        #expect(await eventually { model.lastRemovedCount != nil })
        #expect(model.lastRemovedCount == 5)
        #expect(model.deletionsFinished == 6)
        #expect(model.deleting.isEmpty)
        #expect(model.failures.map(\.worktree.path) == [paths[5]])
        #expect(model.selection == [paths[5]])
        #expect(forgotten.sorted() == paths.prefix(5).sorted())
        #expect(paths.prefix(5).allSatisfy { !FileManager.default.fileExists(atPath: $0) })
        #expect(sandbox.exists("wt-5/untracked.txt"))
        #expect(await eventually { model.freeing == 0 && spaceFreed == 5 })
        #expect(model.staging.pending().isEmpty)
        #expect(model.freeingFailures.isEmpty)
        #expect(await eventually { !model.isScanning && model.allLinked.map(\.path) == [paths[5]] })
    }

    @Test func foldersLeftFromAnEarlierRunAreRemovedAndFailuresAreReportedOnce() async throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }
        let model = WorktreesModel(home: sandbox.url) { _ in 0 }
        let staged = ["one", "two", "stuck"].map { model.staging.directory.appendingPathComponent("\($0).detached") }
        for folder in staged {
            try FileManager.default.createDirectory(at: folder.appendingPathComponent("nested"), withIntermediateDirectories: true)
            try Data(count: 8).write(to: folder.appendingPathComponent("nested/file"))
        }
        let sealed = staged[2].appendingPathComponent("nested").path
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: sealed)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: sealed) }

        model.freeSpace()

        #expect(model.freeing == 3)
        #expect(await eventually { model.freeing == 0 })
        #expect(model.staging.pending().map(\.lastPathComponent) == ["stuck.detached"])
        #expect(model.freeingFailures.count == 1)

        model.freeSpace()
        try await Task.sleep(for: .milliseconds(50))
        #expect(model.freeing == 0)
        #expect(model.freeingFailures.count == 1)
    }

    @Test func deletingManyWorktreesOfOneRepositoryLeavesNoEntryBehind() async throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }
        let paths = try await linkedWorktrees(in: sandbox, count: 48)
        let model = WorktreesModel(home: sandbox.url) { _ in 0 }
        var detached = 0
        model.onSpaceFreed = { detached += 1 }
        model.scan()
        #expect(await eventually { model.hasScanned && !model.isScanning })

        model.delete(model.allLinked, force: false)

        #expect(await eventually { model.lastRemovedCount != nil })
        #expect(model.lastRemovedCount == paths.count)
        #expect(model.failures.isEmpty)
        #expect(await eventually { model.freeing == 0 && detached == paths.count })
        let listed = try await Shell.run("/usr/bin/git", ["-C", sandbox.path("app").path, "worktree", "list", "--porcelain"])
        #expect(listed.stdout.split(separator: "\n").filter { $0.hasPrefix("worktree ") }.count == 1)
    }
}
