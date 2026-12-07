import AppKit
import Foundation
import MacteinanceCore
import Observation

enum KnownSize {
    case size(Int64)
    case pending
    case unknown
}

@MainActor
@Observable
final class DiskModel {
    enum RootChoice: Hashable {
        case home
        case volume
        case custom(URL)
    }

    static let volumeRoot = URL(fileURLWithPath: DiskSnapshot.dataVolumePath)

    private(set) var choice: RootChoice
    private(set) var snapshot: DiskSnapshot?
    private(set) var isRestored = false
    private(set) var partial: [DiskNode] = []
    private(set) var pending: Set<DiskNode.ID> = []
    private(set) var path: [DiskNode] = []
    private(set) var isScanning = false
    private(set) var scannedFiles = 0
    private(set) var scannedBytes: Int64 = 0
    private(set) var scanUnreadable = 0
    var errorMessage: String?

    @ObservationIgnored var onDiskChanged: (() -> Void)?
    @ObservationIgnored var onTreeChanged: (() -> Void)?
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var scanPath: String?
    private let home: URL

    init(home: URL) {
        self.home = home
        choice = Self.storedChoice()
    }

    private static let choiceKey = "disk.root"

    private static func storedChoice() -> RootChoice {
        switch UserDefaults.standard.string(forKey: choiceKey) {
        case nil, "home":
            return .home
        case "volume":
            return .volume
        case let path?:
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else {
                return .home
            }
            return .custom(URL(fileURLWithPath: path))
        }
    }

    private static func storedValue(for choice: RootChoice) -> String {
        switch choice {
        case .home: "home"
        case .volume: "volume"
        case .custom(let url): url.path
        }
    }

    var rootURL: URL {
        switch choice {
        case .home: home
        case .volume: Self.volumeRoot
        case .custom(let url): url
        }
    }

    var rootTitle: String {
        switch choice {
        case .home: "Home"
        case .volume: "Macintosh HD"
        case .custom(let url): url.lastPathComponent
        }
    }

    private var snapshotURL: URL {
        let name = switch choice {
        case .home: "home"
        case .volume: "volume"
        case .custom: "folder"
        }
        return home.appendingPathComponent("Library/Application Support/Macteinance/disk-\(name).scan")
    }

    var root: DiskNode? { snapshot?.root }
    var unreadable: Int { snapshot?.unreadable ?? scanUnreadable }
    var topLevel: [DiskNode] { root?.children ?? partial }
    var visibleChildren: [DiskNode] { path.last?.children ?? topLevel }
    var visibleTotal: Int64 {
        path.last?.size ?? root?.size ?? max(scannedBytes, partial.reduce(0) { $0 + $1.size })
    }
    var visibleSmallerSize: Int64 { (path.last ?? root)?.smallerSize ?? 0 }
    var visibleSmallerCount: Int { (path.last ?? root)?.smallerCount ?? 0 }
    var currentURL: URL { path.reduce(rootURL) { $0.appendingPathComponent($1.name) } }

    func isPending(_ node: DiskNode) -> Bool {
        pending.contains(node.id)
    }

    func select(_ choice: RootChoice) {
        guard choice != self.choice else { return }
        self.choice = choice
        UserDefaults.standard.set(Self.storedValue(for: choice), forKey: Self.choiceKey)
        restore()
    }

    func restore() {
        let generation = begin(keeping: nil)
        let url = snapshotURL
        let rootPath = scanPath ?? ""
        scanTask = Task {
            let stored = await Task.detached { DiskSnapshot.load(from: url, rootPath: rootPath) }.value
            guard self.generation == generation else { return }
            guard let stored else {
                scan()
                return
            }
            isRestored = true
            finish(with: stored)
        }
    }

    func scan() {
        let url = rootURL
        let rootPath = DiskSnapshot.realPath(of: url.path)
        let generation = begin(keeping: rootPath)
        let progress = ScanProgress()
        scanTask = Task {
            let clock = ContinuousClock()
            let started = clock.now
            let ticker = Task {
                var tick = 0
                while !Task.isCancelled, self.generation == generation {
                    publish(progress, items: tick % 4 == 0)
                    tick += 1
                    try? await Task.sleep(for: .milliseconds(150))
                }
            }
            let node = await DiskScanner.scan(root: url, progress: progress)
            ticker.cancel()
            guard self.generation == generation else { return }
            isRestored = false
            finish(with: DiskSnapshot(
                rootPath: rootPath,
                date: .now,
                seconds: (clock.now - started) / .seconds(1),
                unreadable: progress.unreadable,
                root: node
            ))
            save()
        }
    }

    func cancel() {
        guard isScanning else { return }
        scanTask?.cancel()
        generation += 1
        isScanning = false
        scanPath = nil
        partial = []
        pending = []
        if snapshot == nil { path = [] }
        onTreeChanged?()
    }

    func open(_ node: DiskNode) {
        guard node.isDirectory, !isPending(node) else { return }
        path.append(node)
    }

    func jump(to node: DiskNode) {
        path = []
        open(node)
    }

    func navigate(toDepth depth: Int) {
        guard depth < path.count else { return }
        path.removeLast(path.count - depth)
    }

    func url(for node: DiskNode) -> URL {
        currentURL.appendingPathComponent(node.name)
    }

    func reveal(_ node: DiskNode) {
        NSWorkspace.shared.activateFileViewerSelecting([url(for: node)])
    }

    func copyPath(_ node: DiskNode) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url(for: node).path, forType: .string)
    }

    func moveToTrash(_ node: DiskNode) {
        guard let snapshot, !isScanning else { return }
        do {
            try FileManager.default.trashItem(at: url(for: node), resultingItemURL: nil)
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        show(snapshot.with(root: snapshot.root.removing((path + [node])[...])))
        save()
        onDiskChanged?()
        onTreeChanged?()
    }

    func forget(_ paths: [String]) {
        guard let updated = snapshot?.removing(paths: paths.map(DiskSnapshot.realPath(ofEntry:))) else { return }
        show(updated)
        save()
        onTreeChanged?()
    }

    func knownSize(ofPath path: String) -> KnownSize {
        let path = DiskSnapshot.realPath(ofEntry: path)
        if let snapshot { return snapshot.size(ofPath: path).map(KnownSize.size) ?? .unknown }
        guard let scanPath, DiskSnapshot.names(of: path, under: scanPath) != nil else { return .unknown }
        return .pending
    }

    private func begin(keeping rootPath: String?) -> Int {
        scanTask?.cancel()
        generation += 1
        if snapshot?.rootPath != rootPath {
            snapshot = nil
            path = []
        }
        partial = []
        pending = []
        isScanning = true
        scanPath = rootPath ?? DiskSnapshot.realPath(of: rootURL.path)
        scannedFiles = 0
        scannedBytes = 0
        scanUnreadable = 0
        errorMessage = nil
        return generation
    }

    private func finish(with result: DiskSnapshot) {
        isScanning = false
        scanPath = nil
        partial = []
        pending = []
        show(result)
        onTreeChanged?()
    }

    private func show(_ updated: DiskSnapshot) {
        path = updated.root.descendants(along: path.map(\.name))
        snapshot = updated
    }

    private func save() {
        guard let snapshot else { return }
        let url = snapshotURL
        let previous = saveTask
        saveTask = Task.detached(priority: .utility) {
            await previous?.value
            try? snapshot.save(to: url)
        }
    }

    private func publish(_ progress: ScanProgress, items: Bool) {
        scannedFiles = progress.files
        scannedBytes = progress.bytes
        scanUnreadable = progress.unreadable
        guard items, snapshot == nil else { return }
        let top = progress.topLevelItems
        let live = top.scanning
            .filter { $0.bytes >= DiskScanner.defaultMinimumNodeSize }
            .map { DiskNode(name: $0.name, kind: .directory, size: $0.bytes, fileCount: 0) }
        pending = Set(live.map(\.id))
        partial = (top.finished + live).sorted { $0.size > $1.size }
    }
}
