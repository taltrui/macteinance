import Foundation
import MacteinanceCore
import Observation

enum AppSection: String, CaseIterable, Identifiable {
    case overview
    case disk
    case cleanup
    case updates
    case worktrees

    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: "Overview"
        case .disk: "Disk Usage"
        case .cleanup: "Clean Up"
        case .updates: "Updates"
        case .worktrees: "Worktrees"
        }
    }

    var symbol: String {
        switch self {
        case .overview: "gauge.with.dots.needle.50percent"
        case .disk: "internaldrive"
        case .cleanup: "sparkles"
        case .updates: "arrow.down.circle"
        case .worktrees: "arrow.triangle.branch"
        }
    }
}

@MainActor
@Observable
final class AppModel {
    var section: AppSection {
        didSet { UserDefaults.standard.set(section.rawValue, forKey: "section") }
    }

    private(set) var volume: VolumeInfo?
    private(set) var hasFullDiskAccess = true

    let home: URL
    let disk: DiskModel
    let cleanup: CleanupModel
    let updates: UpdatesModel
    let worktrees: WorktreesModel

    @ObservationIgnored private var started = false

    init() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        self.home = home
        section = UserDefaults.standard.string(forKey: "section").flatMap(AppSection.init(rawValue:)) ?? .overview
        disk = DiskModel(home: home)
        cleanup = CleanupModel(home: home)
        updates = UpdatesModel(home: home)
        worktrees = WorktreesModel(home: home)
        disk.onDiskChanged = { [weak self] in self?.refreshVolume() }
        disk.onTreeChanged = { [weak self] in self?.worktrees.resolveSizes() }
        cleanup.onDiskChanged = { [weak self] in self?.diskChanged(removing: $0) }
        worktrees.onDiskChanged = { [weak self] in self?.diskChanged(removing: $0) }
        worktrees.onSpaceFreed = { [weak self] in self?.refreshVolume() }
        worktrees.knownSize = { [weak self] in self?.disk.knownSize(ofPath: $0) ?? .unknown }
    }

    func start() {
        guard !started else { return }
        started = true
        refreshVolume()
        disk.restore()
        cleanup.scan()
        updates.checkAll()
        worktrees.scan()
        worktrees.freeSpace()
    }

    func refresh() {
        refreshVolume()
        switch section {
        case .overview:
            disk.scan()
            cleanup.scan()
            updates.checkAll()
            worktrees.scan(remeasuring: true)
        case .disk:
            disk.scan()
        case .cleanup:
            cleanup.scan()
        case .updates:
            updates.checkAll()
        case .worktrees:
            worktrees.scan(remeasuring: true)
        }
    }

    func refreshVolume() {
        volume = VolumeInfo.load(for: home)
        hasFullDiskAccess = FullDiskAccess.isGranted(home: home)
    }

    private func diskChanged(removing paths: [String]) {
        refreshVolume()
        disk.forget(paths)
    }
}
