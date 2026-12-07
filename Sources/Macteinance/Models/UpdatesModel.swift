import AppKit
import Foundation
import MacteinanceCore
import Observation

@MainActor
@Observable
final class UpdatesModel {
    enum SourceState {
        case checking
        case loaded([UpdateItem])
        case unavailable
        case failed(String)
    }

    struct Job {
        let title: String
        var log: String
        var status: Int32?

        var isRunning: Bool { status == nil }
    }

    private static let logLimit = 200_000

    private(set) var states: [UpdateSource: SourceState] = [:]
    private(set) var lastChecked: Date?
    private(set) var job: Job?
    private let home: URL

    init(home: URL) {
        self.home = home
    }

    var visibleSources: [UpdateSource] {
        UpdateSource.allCases.filter {
            if case .unavailable = states[$0] { return false }
            return states[$0] != nil
        }
    }

    var totalCount: Int {
        UpdateSource.allCases.reduce(0) { $0 + items(for: $1).count }
    }

    var isChecking: Bool {
        states.values.contains {
            if case .checking = $0 { return true }
            return false
        }
    }

    var isJobRunning: Bool { job?.isRunning == true }

    func items(for source: UpdateSource) -> [UpdateItem] {
        if case .loaded(let items) = states[source] { return items }
        return []
    }

    func checkAll() {
        guard !isJobRunning else { return }
        for source in UpdateSource.allCases { check(source) }
    }

    func check(_ source: UpdateSource) {
        if case .checking = states[source] { return }
        states[source] = .checking
        Task {
            do {
                switch try await UpdateChecker.check(source, home: home) {
                case .updates(let items): states[source] = .loaded(items)
                case .unavailable: states[source] = .unavailable
                }
            } catch {
                states[source] = .failed(error.localizedDescription)
            }
            lastChecked = .now
        }
    }

    func perform(_ action: UpdateAction, title: String, source: UpdateSource) {
        switch action {
        case .open(let url):
            NSWorkspace.shared.open(url)
        case .command(let tool, let arguments):
            run(tool, arguments, title: title, source: source)
        }
    }

    func dismissJob() {
        guard !isJobRunning else { return }
        job = nil
    }

    private func run(_ tool: String, _ arguments: [String], title: String, source: UpdateSource) {
        guard !isJobRunning else { return }
        job = Job(title: title, log: "$ \(([tool] + arguments).joined(separator: " "))\n")
        Task {
            var extra: [String: String] = [:]
            if let askpass = Bundle.main.url(forResource: "askpass", withExtension: "sh") {
                extra["SUDO_ASKPASS"] = askpass.path
            }
            let (stream, continuation) = AsyncStream.makeStream(of: String.self)
            let reader = Task {
                for await chunk in stream { append(chunk) }
            }
            var status: Int32 = -1
            var failure: String?
            do {
                status = try await ToolEnvironment.shared.stream(tool, arguments, extraEnvironment: extra) {
                    continuation.yield($0)
                }
            } catch {
                failure = error.localizedDescription
            }
            continuation.finish()
            await reader.value
            if let failure { append(failure + "\n") }
            job?.status = status
            check(source)
        }
    }

    private func append(_ chunk: String) {
        guard var log = job?.log else { return }
        log += chunk
        if log.count > Self.logLimit {
            log = String(log.suffix(Self.logLimit / 2))
        }
        job?.log = log
    }
}
