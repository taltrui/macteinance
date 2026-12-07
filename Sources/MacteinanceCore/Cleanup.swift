import Foundation

public enum CleanupSafety: Sendable {
    case safe
    case review
}

public enum CleanupGroup: String, Sendable, CaseIterable, Identifiable {
    case system = "System"
    case developer = "Developer tools"
    case packages = "Package managers"

    public var id: String { rawValue }
}

public struct CleanupCommand: Sendable, Hashable {
    public let tool: String
    public let arguments: [String]
}

public enum CleanupEstimate: Sendable {
    case unknown
    case homebrewDryRun
    case dockerBuildCache
}

public struct CleanupTarget: Sendable, Identifiable {
    public enum Kind: Sendable {
        case contents(roots: [URL], excluding: Set<String>)
        case commands([CleanupCommand], estimate: CleanupEstimate)
    }

    public let id: String
    public let title: String
    public let detail: String
    public let group: CleanupGroup
    public let safety: CleanupSafety
    public let kind: Kind
}

public struct CleanupEntry: Sendable, Identifiable, Hashable {
    public let url: URL
    public let size: Int64

    public var id: String { url.path }
    public var name: String { url.lastPathComponent }
}

public struct CleanupScanResult: Sendable, Identifiable {
    public let target: CleanupTarget
    public let entries: [CleanupEntry]
    public let estimatedSize: Int64?
    public let needsFullDiskAccess: Bool

    public var id: String { target.id }
}

public struct CleanupRequest: Sendable {
    public let target: CleanupTarget
    public let entries: [CleanupEntry]
    public let estimatedSize: Int64?

    public init(target: CleanupTarget, entries: [CleanupEntry], estimatedSize: Int64?) {
        self.target = target
        self.entries = entries
        self.estimatedSize = estimatedSize
    }
}

public struct CleanupFailure: Sendable, Identifiable {
    public let subject: String
    public let message: String

    public var id: String { subject }
}

public struct CleanupOutcome: Sendable {
    public var freedBytes: Int64 = 0
    public var removedCount = 0
    public var failures: [CleanupFailure] = []
}

public enum CleanupCatalog {
    public static func targets(home: URL) -> [CleanupTarget] {
        func path(_ relative: String) -> URL { home.appendingPathComponent(relative) }
        let caches = "Library/Caches"
        let developer = "Library/Developer"

        return [
            CleanupTarget(
                id: "app-caches",
                title: "Application caches",
                detail: "Files apps regenerate on demand. Some apps open slower the first time.",
                group: .system,
                safety: .safe,
                kind: .contents(
                    roots: [path(caches)],
                    excluding: ["Homebrew", "CocoaPods", "Yarn", "pip", "org.swift.swiftpm", "ms-playwright", "Cypress"]
                )
            ),
            CleanupTarget(
                id: "logs",
                title: "Logs and crash reports",
                detail: "Diagnostic output apps have already written.",
                group: .system,
                safety: .safe,
                kind: .contents(roots: [path("Library/Logs")], excluding: [])
            ),
            CleanupTarget(
                id: "trash",
                title: "Trash",
                detail: "Everything currently in the Trash, permanently.",
                group: .system,
                safety: .review,
                kind: .contents(roots: [path(".Trash")], excluding: [])
            ),
            CleanupTarget(
                id: "xcode-derived-data",
                title: "Xcode DerivedData",
                detail: "Build products and indexes. Xcode rebuilds them on the next build.",
                group: .developer,
                safety: .safe,
                kind: .contents(roots: [path("\(developer)/Xcode/DerivedData")], excluding: [])
            ),
            CleanupTarget(
                id: "xcode-device-support",
                title: "Xcode device support",
                detail: "Debug symbols copied from connected devices. Recreated when a device connects.",
                group: .developer,
                safety: .safe,
                kind: .contents(
                    roots: ["iOS", "watchOS", "tvOS", "visionOS"].map { path("\(developer)/Xcode/\($0) DeviceSupport") },
                    excluding: []
                )
            ),
            CleanupTarget(
                id: "simulator-caches",
                title: "Simulator caches",
                detail: "Shared caches the Simulator rebuilds on launch.",
                group: .developer,
                safety: .safe,
                kind: .contents(roots: [path("\(developer)/CoreSimulator/Caches")], excluding: [])
            ),
            CleanupTarget(
                id: "simulators-unavailable",
                title: "Unavailable simulators",
                detail: "Simulator devices whose runtime is no longer installed.",
                group: .developer,
                safety: .safe,
                kind: .commands(
                    [CleanupCommand(tool: "xcrun", arguments: ["simctl", "delete", "unavailable"])],
                    estimate: .unknown
                )
            ),
            CleanupTarget(
                id: "xcode-archives",
                title: "Xcode archives",
                detail: "Needed to symbolicate crashes and re-export builds you already shipped.",
                group: .developer,
                safety: .review,
                kind: .contents(roots: [path("\(developer)/Xcode/Archives")], excluding: [])
            ),
            CleanupTarget(
                id: "test-browsers",
                title: "Playwright and Cypress browsers",
                detail: "Downloaded test browsers. Tests fail until you reinstall them.",
                group: .developer,
                safety: .review,
                kind: .contents(roots: [path("\(caches)/ms-playwright"), path("\(caches)/Cypress")], excluding: [])
            ),
            CleanupTarget(
                id: "docker",
                title: "Docker build cache and dangling images",
                detail: "Layers no container uses. The next image build starts cold.",
                group: .developer,
                safety: .review,
                kind: .commands(
                    [
                        CleanupCommand(tool: "docker", arguments: ["builder", "prune", "--force"]),
                        CleanupCommand(tool: "docker", arguments: ["image", "prune", "--force"]),
                    ],
                    estimate: .dockerBuildCache
                )
            ),
            CleanupTarget(
                id: "homebrew",
                title: "Homebrew downloads and old versions",
                detail: "Cached bottles and superseded formula versions.",
                group: .packages,
                safety: .safe,
                kind: .commands(
                    [CleanupCommand(tool: "brew", arguments: ["cleanup", "--prune=all", "-s"])],
                    estimate: .homebrewDryRun
                )
            ),
            CleanupTarget(
                id: "npm",
                title: "npm cache",
                detail: "Downloaded tarballs, npx installs and debug logs.",
                group: .packages,
                safety: .safe,
                kind: .contents(roots: [path(".npm/_cacache"), path(".npm/_npx"), path(".npm/_logs")], excluding: [])
            ),
            CleanupTarget(
                id: "pnpm",
                title: "pnpm store",
                detail: "Packages no project references any more.",
                group: .packages,
                safety: .safe,
                kind: .commands([CleanupCommand(tool: "pnpm", arguments: ["store", "prune"])], estimate: .unknown)
            ),
            CleanupTarget(
                id: "yarn",
                title: "Yarn cache",
                detail: "Downloaded packages. Yarn fetches them again when needed.",
                group: .packages,
                safety: .safe,
                kind: .contents(roots: [path("\(caches)/Yarn")], excluding: [])
            ),
            CleanupTarget(
                id: "bun",
                title: "Bun cache",
                detail: "Downloaded packages. Bun fetches them again when needed.",
                group: .packages,
                safety: .safe,
                kind: .contents(roots: [path(".bun/install/cache")], excluding: [])
            ),
            CleanupTarget(
                id: "cocoapods",
                title: "CocoaPods cache",
                detail: "Downloaded pods. Fetched again on the next pod install.",
                group: .packages,
                safety: .safe,
                kind: .contents(roots: [path("\(caches)/CocoaPods")], excluding: [])
            ),
            CleanupTarget(
                id: "swiftpm",
                title: "Swift Package Manager cache",
                detail: "Cloned package repositories. Fetched again on the next resolve.",
                group: .packages,
                safety: .safe,
                kind: .contents(roots: [path("\(caches)/org.swift.swiftpm")], excluding: [])
            ),
            CleanupTarget(
                id: "python",
                title: "Python package caches",
                detail: "pip and uv downloads. Fetched again on the next install.",
                group: .packages,
                safety: .safe,
                kind: .contents(roots: [path("\(caches)/pip"), path(".cache/uv")], excluding: [])
            ),
            CleanupTarget(
                id: "gradle",
                title: "Gradle caches",
                detail: "Downloaded dependencies and build caches.",
                group: .packages,
                safety: .safe,
                kind: .contents(roots: [path(".gradle/caches")], excluding: [])
            ),
            CleanupTarget(
                id: "cargo",
                title: "Cargo registry cache",
                detail: "Downloaded crate archives. Fetched again on the next build.",
                group: .packages,
                safety: .safe,
                kind: .contents(roots: [path(".cargo/registry/cache")], excluding: [])
            ),
            CleanupTarget(
                id: "tool-caches",
                title: "Command-line tool caches",
                detail: "Everything in ~/.cache. Some tools keep downloaded runtimes here.",
                group: .packages,
                safety: .review,
                kind: .contents(roots: [path(".cache")], excluding: ["uv"])
            ),
        ]
    }
}

public enum SafeDeleterError: LocalizedError, Equatable {
    case notInsideCleanupRoot(String)
    case rootOutsideHome(String)
    case protectedRoot(String)

    public var errorDescription: String? {
        switch self {
        case .notInsideCleanupRoot(let path): "\(path) is not a direct child of a cleanup location"
        case .rootOutsideHome(let path): "\(path) is outside the home folder"
        case .protectedRoot(let path): "\(path) is a protected folder"
        }
    }
}

public enum SafeDeleter {
    static let protectedTopLevel: Set<String> = [
        "Library", "Documents", "Desktop", "Downloads", "Pictures", "Movies", "Music", "Applications", "Public",
    ]

    public static func validate(_ url: URL, roots: [URL], home: URL) throws {
        let homePath = home.standardizedFileURL.path
        let target = url.standardizedFileURL
        let parent = target.deletingLastPathComponent().path
        guard
            !target.lastPathComponent.isEmpty,
            let root = roots.map(\.standardizedFileURL.path).first(where: { $0 == parent })
        else { throw SafeDeleterError.notInsideCleanupRoot(url.path) }
        guard root.hasPrefix(homePath + "/") else { throw SafeDeleterError.rootOutsideHome(root) }
        let relative = root.dropFirst(homePath.count + 1).split(separator: "/")
        if relative.count == 1, protectedTopLevel.contains(String(relative[0])) {
            throw SafeDeleterError.protectedRoot(root)
        }
    }

    public static func remove(_ url: URL, roots: [URL], home: URL) throws {
        try validate(url, roots: roots, home: home)
        try FileManager.default.removeItem(at: url)
    }
}

public enum ByteSizeParser {
    public static func parse(_ text: String, base: Double) -> Int64? {
        guard
            let match = text.firstMatch(of: /([0-9]+(?:[.,][0-9]+)?)\s*([kKmMgGtT]?)i?[bB]/),
            let value = Double(match.1.replacingOccurrences(of: ",", with: "."))
        else { return nil }
        let exponent: Double = switch match.2.lowercased() {
        case "k": 1
        case "m": 2
        case "g": 3
        case "t": 4
        default: 0
        }
        return Int64(value * pow(base, exponent))
    }

    public static func homebrewEstimate(from output: String) -> Int64 {
        guard let match = output.firstMatch(of: /approximately\s+([0-9.,]+\s*[KMGT]?B)/) else { return 0 }
        return parse(String(match.1), base: 1024) ?? 0
    }

    public static func dockerBuildCacheEstimate(from output: String) -> Int64? {
        struct Row: Decodable {
            let type: String
            let reclaimable: String

            enum CodingKeys: String, CodingKey {
                case type = "Type"
                case reclaimable = "Reclaimable"
            }
        }
        let rows = output.split(separator: "\n").compactMap { try? JSONDecoder().decode(Row.self, from: Data($0.utf8)) }
        guard let row = rows.first(where: { $0.type == "Build Cache" }) else { return nil }
        return parse(row.reclaimable, base: 1000)
    }
}

public enum CleanupScanner {
    public static func scan(home: URL, environment: ToolEnvironment = .shared) async -> [CleanupScanResult] {
        let targets = CleanupCatalog.targets(home: home)
        return await concurrentMap(targets, limit: 4) { await scan($0, environment: environment) }.compactMap { $0 }
    }

    static func scan(_ target: CleanupTarget, environment: ToolEnvironment) async -> CleanupScanResult? {
        switch target.kind {
        case .contents(let roots, let excluded):
            var candidates: [URL] = []
            var existing = false
            var denied = false
            for root in roots {
                do {
                    let names = try FileManager.default.contentsOfDirectory(atPath: root.path)
                    existing = true
                    candidates += names.filter { !excluded.contains($0) }.map { root.appendingPathComponent($0) }
                } catch let error as CocoaError where error.code == .fileReadNoPermission {
                    existing = true
                    denied = true
                } catch {
                    continue
                }
            }
            guard existing else { return nil }
            let entries = await concurrentMap(candidates, limit: 4) { url in
                CleanupEntry(url: url, size: await DiskScanner.measure(url).size)
            }
            let sorted = entries.filter { $0.size > 0 }.sorted { $0.size > $1.size }
            guard denied || !sorted.isEmpty else { return nil }
            return CleanupScanResult(
                target: target,
                entries: sorted,
                estimatedSize: sorted.reduce(0) { $0 + $1.size },
                needsFullDiskAccess: denied
            )

        case .commands(let commands, let estimate):
            for tool in Set(commands.map(\.tool)) {
                guard await environment.locate(tool) != nil else { return nil }
            }
            let size: Int64?
            switch estimate {
            case .unknown:
                size = nil
            case .homebrewDryRun:
                guard
                    let result = try? await environment.run("brew", ["cleanup", "--dry-run", "--prune=all", "-s"], timeout: 120),
                    result.succeeded
                else { return nil }
                size = ByteSizeParser.homebrewEstimate(from: result.stdout)
            case .dockerBuildCache:
                guard
                    let result = try? await environment.run("docker", ["system", "df", "--format", "{{json .}}"], timeout: 5),
                    result.succeeded,
                    let estimate = ByteSizeParser.dockerBuildCacheEstimate(from: result.stdout)
                else { return nil }
                size = estimate
            }
            if size == 0 { return nil }
            return CleanupScanResult(target: target, entries: [], estimatedSize: size, needsFullDiskAccess: false)
        }
    }
}

public enum CleanupRunner {
    public static func run(
        _ requests: [CleanupRequest],
        home: URL,
        environment: ToolEnvironment = .shared,
        onProgress: @escaping @Sendable (String) -> Void = { _ in }
    ) async -> CleanupOutcome {
        var outcome = CleanupOutcome()
        for request in requests {
            guard !Task.isCancelled else { break }
            onProgress(request.target.title)
            switch request.target.kind {
            case .contents(let roots, _):
                for entry in request.entries {
                    do {
                        try SafeDeleter.remove(entry.url, roots: roots, home: home)
                        outcome.freedBytes += entry.size
                        outcome.removedCount += 1
                    } catch {
                        outcome.failures.append(CleanupFailure(subject: entry.url.path, message: error.localizedDescription))
                    }
                }
            case .commands(let commands, _):
                var failed = false
                for command in commands {
                    do {
                        let result = try await environment.run(command.tool, command.arguments, timeout: 900)
                        if !result.succeeded {
                            failed = true
                            outcome.failures.append(CleanupFailure(
                                subject: ([command.tool] + command.arguments).joined(separator: " "),
                                message: result.failureMessage
                            ))
                        }
                    } catch {
                        failed = true
                        outcome.failures.append(CleanupFailure(
                            subject: ([command.tool] + command.arguments).joined(separator: " "),
                            message: error.localizedDescription
                        ))
                    }
                }
                if !failed {
                    outcome.freedBytes += request.estimatedSize ?? 0
                    outcome.removedCount += 1
                }
            }
        }
        return outcome
    }
}
