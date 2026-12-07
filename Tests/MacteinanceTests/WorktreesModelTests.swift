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
}
