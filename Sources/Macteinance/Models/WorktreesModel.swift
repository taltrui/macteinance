import AppKit
import Foundation
import MacteinanceCore
import Observation

@MainActor
@Observable
final class WorktreesModel {
    enum SortOrder: String, CaseIterable, Identifiable {
        case name = "Name"
        case size = "Size"
        case lastCommit = "Last Commit"

        var id: String { rawValue }
    }

    private static let rootsKey = "worktrees.roots"
    private static let maximumMeasurers = 2
    private static let maximumRemovers = 8

    private(set) var repositories: [GitRepository] = []
    private(set) var statuses: [String: WorktreeStatus] = [:]
    private(set) var sizes: [String: Int64] = [:]
    private(set) var isScanning = false
    private(set) var isDeleting = false
    private(set) var hasScanned = false
    private(set) var deleting: Set<String> = []
    private(set) var deletionsFinished = 0
    private(set) var deletionsTotal = 0
    private(set) var failures: [WorktreeRemoval] = []
    private(set) var lastRemovedCount: Int?
    private(set) var freeing = 0
    private(set) var freeingFailures: [String] = []
    private(set) var roots: [URL]
    var selection: Set<String> = []
    var sortOrder: SortOrder = .name

    @ObservationIgnored var onDiskChanged: (([String]) -> Void)?
    @ObservationIgnored var onSpaceFreed: (() -> Void)?
    @ObservationIgnored var knownSize: ((String) -> KnownSize)?
    @ObservationIgnored private var unmeasured: [String] = []
    @ObservationIgnored private var measuring: Set<String> = []
    @ObservationIgnored private var measurers = 0
    @ObservationIgnored private var measuresMissingSizes = false
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var isFreeing = false
    @ObservationIgnored private var unremovable: Set<String> = []
    let staging: StagedRemovals
    private let home: URL
    private let measure: @Sendable (URL) async -> Int64

    init(home: URL, measure: @escaping @Sendable (URL) async -> Int64 = { await DiskScanner.measure($0).size }) {
        self.home = home
        self.measure = measure
        staging = StagedRemovals(home: home)
        let stored = UserDefaults.standard.stringArray(forKey: Self.rootsKey) ?? []
        roots = stored.isEmpty ? [home] : stored.map { URL(fileURLWithPath: $0) }
    }

    var isBusy: Bool { isScanning || isDeleting }
    var allLinked: [Worktree] { repositories.flatMap(\.linked) }
    var totalSize: Int64 { allLinked.reduce(0) { $0 + (sizes[$1.path] ?? 0) } }
    var missingSizes: Int { allLinked.count { !$0.isPrunable && sizes[$0.path] == nil } }
    var selectedWorktrees: [Worktree] { allLinked.filter { selection.contains($0.path) } }
    var selectedSize: Int64 { selectedWorktrees.reduce(0) { $0 + (sizes[$1.path] ?? 0) } }
    var selectedWithChanges: [Worktree] { selectedWorktrees.filter(hasChanges) }

    func hasChanges(_ worktree: Worktree) -> Bool {
        (statuses[worktree.path]?.changedFiles ?? 0) > 0
    }

    func linked(in repository: GitRepository) -> [Worktree] {
        switch sortOrder {
        case .name:
            repository.linked.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .size:
            repository.linked.sorted { (sizes[$0.path] ?? 0) > (sizes[$1.path] ?? 0) }
        case .lastCommit:
            repository.linked.sorted {
                (statuses[$0.path]?.lastCommit ?? .distantPast) < (statuses[$1.path]?.lastCommit ?? .distantPast)
            }
        }
    }

    func size(of repository: GitRepository) -> Int64 {
        repository.linked.reduce(0) { $0 + (sizes[$1.path] ?? 0) }
    }

    func isFullySelected(_ repository: GitRepository) -> Bool {
        repository.linked.allSatisfy { selection.contains($0.path) }
    }

    func toggleAll(in repository: GitRepository) {
        let paths = repository.linked.map(\.path)
        if isFullySelected(repository) {
            selection.subtract(paths)
        } else {
            selection.formUnion(paths)
        }
    }

    func setSelected(_ selected: Bool, _ worktree: Worktree) {
        if selected {
            selection.insert(worktree.path)
        } else {
            selection.remove(worktree.path)
        }
    }

    func addRoot(_ url: URL) {
        guard !roots.contains(url) else { return }
        setRoots(roots + [url])
    }

    func removeRoot(_ url: URL) {
        let remaining = roots.filter { $0 != url }
        setRoots(remaining.isEmpty ? [home] : remaining)
    }

    func resetRoots() {
        setRoots([home])
    }

    func reveal(_ worktree: Worktree) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: worktree.path)])
    }

    func copyPath(_ worktree: Worktree) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(worktree.path, forType: .string)
    }

    func scan(remeasuring: Bool = false) {
        guard !isBusy else { return }
        isScanning = true
        generation += 1
        let generation = generation
        let roots = roots
        Task {
            let found = await GitWorktrees.repositories(roots: roots)
            repositories = found.filter { !$0.linked.isEmpty }
            let linked = allLinked
            let paths = Set(linked.map(\.path))
            selection.formIntersection(paths)
            statuses = statuses.filter { paths.contains($0.key) }
            sizes = remeasuring ? [:] : sizes.filter { paths.contains($0.key) }
            isScanning = false
            hasScanned = true
            resolveSizes()
            _ = await concurrentMap(linked, limit: 3) { worktree in
                let status = await GitWorktrees.status(of: worktree)
                await self.store(status, for: worktree, generation: generation)
            }
        }
    }

    func measureMissingSizes() {
        measuresMissingSizes = true
        resolveSizes()
    }

    func resolveSizes() {
        var resolved = sizes
        for worktree in allLinked {
            switch knownSize?(worktree.path) ?? .unknown {
            case .size(let size):
                resolved[worktree.path] = size
            case .pending:
                continue
            case .unknown:
                guard measuresMissingSizes, resolved[worktree.path] == nil else { continue }
                if measuring.insert(worktree.path).inserted { unmeasured.append(worktree.path) }
            }
        }
        if resolved != sizes { sizes = resolved }
        for _ in 0..<min(Self.maximumMeasurers - measurers, unmeasured.count) {
            measurers += 1
            Task { await measureQueued() }
        }
    }

    private func measureQueued() async {
        while !unmeasured.isEmpty {
            let path = unmeasured.removeFirst()
            if needsSize(path) {
                let size = await measure(URL(fileURLWithPath: path))
                if needsSize(path) { sizes[path] = size }
            }
            measuring.remove(path)
        }
        measurers -= 1
    }

    private func needsSize(_ path: String) -> Bool {
        sizes[path] == nil && allLinked.contains { $0.path == path }
    }

    func delete(_ worktrees: [Worktree], force: Bool) {
        guard !isBusy, !worktrees.isEmpty else { return }
        let owners = Dictionary(
            repositories.flatMap { repository in repository.linked.map { ($0.path, repository) } },
            uniquingKeysWith: { first, _ in first }
        )
        let targets = worktrees.compactMap { worktree in owners[worktree.path].map { (worktree, $0) } }
        isDeleting = true
        failures = []
        lastRemovedCount = nil
        deletionsFinished = 0
        deletionsTotal = targets.count
        let staging = staging
        Task {
            let removals = await concurrentMap(targets, limit: Self.maximumRemovers) { target in
                await self.began(target.0)
                let removal = await GitWorktrees.remove(target.0, from: target.1, force: force, staging: staging)
                await self.finished(removal)
                return removal
            }
            let removed = removals.filter(\.succeeded).map(\.worktree.path)
            isDeleting = false
            failures = removals.filter { !$0.succeeded }
            lastRemovedCount = removed.count
            onDiskChanged?(removed)
            scan()
            freeSpace()
        }
    }

    func freeSpace() {
        freeing = stagedFolders().count
        guard !isFreeing, freeing > 0 else { return }
        isFreeing = true
        let staging = staging
        Task {
            while case let folders = stagedFolders(), !folders.isEmpty {
                _ = await concurrentMap(folders, limit: Self.maximumRemovers) { folder in
                    let error = await staging.purge(folder)
                    await self.freed(folder, error: error)
                }
            }
            isFreeing = false
        }
    }

    func dismissResult() {
        failures = []
        lastRemovedCount = nil
    }

    func dismissFreeingFailures() {
        freeingFailures = []
    }

    func revealStagedFolders() {
        NSWorkspace.shared.activateFileViewerSelecting(staging.pending())
    }

    private func began(_ worktree: Worktree) {
        deleting.insert(worktree.path)
    }

    private func finished(_ removal: WorktreeRemoval) {
        deleting.remove(removal.worktree.path)
        deletionsFinished += 1
        if removal.succeeded { selection.remove(removal.worktree.path) }
    }

    private func stagedFolders() -> [URL] {
        staging.pending().filter { !unremovable.contains($0.path) }
    }

    private func freed(_ folder: URL, error: String?) {
        if let error {
            unremovable.insert(folder.path)
            freeingFailures.append(error)
        }
        freeing = stagedFolders().count
        onSpaceFreed?()
    }

    private func setRoots(_ updated: [URL]) {
        roots = updated
        UserDefaults.standard.set(updated.map(\.path), forKey: Self.rootsKey)
        scan()
    }

    private func store(_ status: WorktreeStatus?, for worktree: Worktree, generation: Int) {
        guard generation == self.generation else { return }
        statuses[worktree.path] = status
    }
}
