import Foundation
import MacteinanceCore
import Observation

@MainActor
@Observable
final class CleanupModel {
    private static let overridesKey = "cleanup.targetOverrides"

    private(set) var results: [CleanupScanResult] = []
    private(set) var isScanning = false
    private(set) var isCleaning = false
    private(set) var hasScanned = false
    private(set) var progressTitle: String?
    private(set) var lastOutcome: CleanupOutcome?
    private var overrides: [String: Bool]
    private var excludedEntries: Set<String> = []

    @ObservationIgnored var onDiskChanged: (([String]) -> Void)?
    private let home: URL

    init(home: URL) {
        self.home = home
        overrides = UserDefaults.standard.dictionary(forKey: Self.overridesKey) as? [String: Bool] ?? [:]
    }

    var isBusy: Bool { isScanning || isCleaning }

    var selectedSize: Int64 { results.reduce(0) { $0 + selectedSize(of: $1) } }
    var totalSize: Int64 { results.reduce(0) { $0 + ($1.estimatedSize ?? 0) } }
    var selectedCount: Int { requests.count }

    var hasUnsizedSelection: Bool {
        results.contains { isEnabled($0) && $0.estimatedSize == nil && !$0.needsFullDiskAccess }
    }

    func results(in group: CleanupGroup) -> [CleanupScanResult] {
        results.filter { $0.target.group == group }
    }

    func isEnabled(_ result: CleanupScanResult) -> Bool {
        guard isSelectable(result) else { return false }
        return overrides[result.id] ?? (result.target.safety == .safe)
    }

    func isSelectable(_ result: CleanupScanResult) -> Bool {
        if case .contents = result.target.kind { return !result.entries.isEmpty }
        return true
    }

    func setEnabled(_ enabled: Bool, for result: CleanupScanResult) {
        overrides[result.id] = enabled
        UserDefaults.standard.set(overrides, forKey: Self.overridesKey)
    }

    func isIncluded(_ entry: CleanupEntry) -> Bool {
        !excludedEntries.contains(entry.id)
    }

    func setIncluded(_ included: Bool, for entry: CleanupEntry) {
        if included {
            excludedEntries.remove(entry.id)
        } else {
            excludedEntries.insert(entry.id)
        }
    }

    func selectedSize(of result: CleanupScanResult) -> Int64 {
        guard isEnabled(result) else { return 0 }
        if case .commands = result.target.kind { return result.estimatedSize ?? 0 }
        return result.entries.reduce(0) { $0 + (isIncluded($1) ? $1.size : 0) }
    }

    var requests: [CleanupRequest] {
        results.compactMap { result in
            guard isEnabled(result) else { return nil }
            switch result.target.kind {
            case .commands:
                return CleanupRequest(target: result.target, entries: [], estimatedSize: result.estimatedSize)
            case .contents:
                let entries = result.entries.filter(isIncluded)
                return entries.isEmpty ? nil : CleanupRequest(target: result.target, entries: entries, estimatedSize: nil)
            }
        }
    }

    func scan() {
        guard !isBusy else { return }
        isScanning = true
        Task {
            results = await CleanupScanner.scan(home: home)
            isScanning = false
            hasScanned = true
        }
    }

    func clean() {
        guard !isBusy else { return }
        let requests = requests
        guard !requests.isEmpty else { return }
        isCleaning = true
        lastOutcome = nil
        Task {
            let (stream, continuation) = AsyncStream.makeStream(of: String.self)
            let reader = Task {
                for await title in stream { progressTitle = title }
            }
            let outcome = await CleanupRunner.run(requests, home: home) { continuation.yield($0) }
            continuation.finish()
            await reader.value
            progressTitle = nil
            lastOutcome = outcome
            isCleaning = false
            onDiskChanged?(requests.flatMap(\.entries).map(\.url.path).filter { !FileManager.default.fileExists(atPath: $0) })
            scan()
        }
    }

    func dismissOutcome() {
        lastOutcome = nil
    }
}
