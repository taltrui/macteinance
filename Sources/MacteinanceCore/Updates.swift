import Foundation

public enum UpdateSource: String, Sendable, CaseIterable, Identifiable {
    case macOS
    case appStore
    case homebrew
    case npm
    case pnpm

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .macOS: "macOS"
        case .appStore: "App Store"
        case .homebrew: "Homebrew"
        case .npm: "npm global packages"
        case .pnpm: "pnpm global packages"
        }
    }
}

public enum UpdateAction: Sendable, Hashable {
    case command(tool: String, arguments: [String])
    case open(URL)
}

public struct UpdateItem: Sendable, Identifiable, Hashable {
    public let source: UpdateSource
    public let name: String
    public let installedVersion: String?
    public let availableVersion: String
    public let note: String?
    public let action: UpdateAction?

    public var id: String { "\(source.rawValue)/\(name)" }

    public init(
        source: UpdateSource,
        name: String,
        installedVersion: String?,
        availableVersion: String,
        note: String? = nil,
        action: UpdateAction?
    ) {
        self.source = source
        self.name = name
        self.installedVersion = installedVersion
        self.availableVersion = availableVersion
        self.note = note
        self.action = action
    }
}

public enum UpdateLinks {
    public static let softwareUpdateSettings = URL(
        string: "x-apple.systempreferences:com.apple.Software-Update-Settings.extension"
    )!
    public static let appStoreUpdates = URL(string: "macappstore://showUpdatesPage")!

    public static func appStorePage(trackID: Int) -> URL {
        URL(string: "macappstore://apps.apple.com/app/id\(trackID)")!
    }
}

public enum UpdatePlanner {
    public static func bulkAction(for source: UpdateSource, items: [UpdateItem]) -> UpdateAction? {
        let actionable = items.filter { $0.action != nil }
        guard !actionable.isEmpty else { return nil }
        switch source {
        case .macOS:
            return .open(UpdateLinks.softwareUpdateSettings)
        case .appStore:
            return .open(UpdateLinks.appStoreUpdates)
        case .homebrew:
            return .command(tool: "brew", arguments: ["upgrade"])
        case .npm:
            return .command(tool: "npm", arguments: ["install", "--global"] + actionable.map { "\($0.name)@latest" })
        case .pnpm:
            return .command(tool: "pnpm", arguments: ["add", "--global"] + actionable.map { "\($0.name)@latest" })
        }
    }
}

public enum VersionComparator {
    public static func isNewer(_ candidate: String, than installed: String) -> Bool {
        let left = components(candidate)
        let right = components(installed)
        for index in 0..<max(left.count, right.count) {
            let a = index < left.count ? left[index] : 0
            let b = index < right.count ? right[index] : 0
            if a != b { return a > b }
        }
        return false
    }

    private static func components(_ version: String) -> [Int] {
        version.split(whereSeparator: { !$0.isNumber }).map { Int($0) ?? 0 }
    }
}

public enum SoftwareUpdateParser {
    public static func parse(_ output: String) -> [UpdateItem] {
        let lines = output.components(separatedBy: .newlines)
        var items: [UpdateItem] = []
        for (index, line) in lines.enumerated() {
            guard let label = line.firstMatch(of: /^\s*\*\s+Label:\s+(.+)$/) else { continue }
            let details = index + 1 < lines.count ? lines[index + 1] : ""
            let title = details.firstMatch(of: /Title:\s+(.+?),\s+Version:/).map { String($0.1) }
            let version = details.firstMatch(of: /Version:\s+([^,]+)/).map { String($0.1) }
            let size = details.firstMatch(of: /Size:\s+([0-9]+)KiB/).flatMap { Int64($0.1) }.map { $0 * 1024 }
            let restart = details.contains("Action: restart")
            let notes = [
                size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) },
                restart ? "restart required" : nil,
            ].compactMap { $0 }
            items.append(UpdateItem(
                source: .macOS,
                name: title ?? String(label.1).trimmingCharacters(in: .whitespaces),
                installedVersion: nil,
                availableVersion: version?.trimmingCharacters(in: .whitespaces) ?? "",
                note: notes.isEmpty ? nil : notes.joined(separator: " · "),
                action: .open(UpdateLinks.softwareUpdateSettings)
            ))
        }
        return items
    }
}

public enum HomebrewParser {
    private struct Versions: Decodable {
        let values: [String]

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let list = try? container.decode([String].self) {
                values = list
            } else {
                values = [try container.decode(String.self)]
            }
        }
    }

    private struct Entry: Decodable {
        let name: String
        let installed_versions: Versions
        let current_version: String
        let pinned: Bool?
    }

    private struct Outdated: Decodable {
        let formulae: [Entry]
        let casks: [Entry]
    }

    public static func parse(_ json: Data) throws -> [UpdateItem] {
        let outdated = try JSONDecoder().decode(Outdated.self, from: json)
        func items(_ entries: [Entry], cask: Bool) -> [UpdateItem] {
            entries.map { entry in
                let pinned = entry.pinned ?? false
                let notes = [cask ? "cask" : nil, pinned ? "pinned" : nil].compactMap { $0 }
                return UpdateItem(
                    source: .homebrew,
                    name: entry.name,
                    installedVersion: entry.installed_versions.values.last,
                    availableVersion: entry.current_version,
                    note: notes.isEmpty ? nil : notes.joined(separator: " · "),
                    action: pinned
                        ? nil
                        : .command(tool: "brew", arguments: cask ? ["upgrade", "--cask", entry.name] : ["upgrade", entry.name])
                )
            }
        }
        return items(outdated.formulae, cask: false) + items(outdated.casks, cask: true)
    }
}

public enum NodePackageParser {
    private struct Entry: Decodable {
        let current: String?
        let latest: String?
    }

    public static func parse(_ json: Data, source: UpdateSource) -> [UpdateItem] {
        guard let packages = try? JSONDecoder().decode([String: Entry].self, from: json) else { return [] }
        return packages.compactMap { name, entry -> UpdateItem? in
            guard let latest = entry.latest, latest != entry.current else { return nil }
            let action: UpdateAction = source == .pnpm
                ? .command(tool: "pnpm", arguments: ["add", "--global", "\(name)@latest"])
                : .command(tool: "npm", arguments: ["install", "--global", "\(name)@latest"])
            return UpdateItem(
                source: source,
                name: name,
                installedVersion: entry.current,
                availableVersion: latest,
                action: action
            )
        }
        .sorted { $0.name < $1.name }
    }
}

public struct InstalledStoreApp: Sendable, Hashable {
    public let name: String
    public let bundleIdentifier: String
    public let version: String

    public init(name: String, bundleIdentifier: String, version: String) {
        self.name = name
        self.bundleIdentifier = bundleIdentifier
        self.version = version
    }
}

public struct StoreListing: Sendable, Hashable {
    public let version: String
    public let trackID: Int
    public let minimumSystemVersion: String?
}

public enum AppStoreCatalog {
    public static func installedApps(in directories: [URL]) -> [InstalledStoreApp] {
        directories.flatMap { directory -> [InstalledStoreApp] in
            let contents = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
            return contents.compactMap { url in
                guard
                    url.pathExtension == "app",
                    FileManager.default.fileExists(atPath: url.appendingPathComponent("Contents/_MASReceipt/receipt").path),
                    let bundle = Bundle(url: url),
                    let identifier = bundle.bundleIdentifier,
                    let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
                else { return nil }
                return InstalledStoreApp(
                    name: url.deletingPathExtension().lastPathComponent,
                    bundleIdentifier: identifier,
                    version: version
                )
            }
        }
    }

    public static func parseLookup(_ json: Data) -> StoreListing? {
        struct Response: Decodable {
            struct Result: Decodable {
                let version: String
                let trackId: Int
                let minimumOsVersion: String?
            }

            let results: [Result]
        }
        guard let result = try? JSONDecoder().decode(Response.self, from: json).results.first else { return nil }
        return StoreListing(version: result.version, trackID: result.trackId, minimumSystemVersion: result.minimumOsVersion)
    }

    public static func updateItem(for app: InstalledStoreApp, listing: StoreListing, systemVersion: String) -> UpdateItem? {
        guard VersionComparator.isNewer(listing.version, than: app.version) else { return nil }
        let blocked = listing.minimumSystemVersion.map { VersionComparator.isNewer($0, than: systemVersion) } ?? false
        return UpdateItem(
            source: .appStore,
            name: app.name,
            installedVersion: app.version,
            availableVersion: listing.version,
            note: blocked ? "requires macOS \(listing.minimumSystemVersion ?? "")" : nil,
            action: .open(UpdateLinks.appStorePage(trackID: listing.trackID))
        )
    }
}

public enum UpdateCheckResult: Sendable {
    case updates([UpdateItem])
    case unavailable
}

public enum UpdateChecker {
    public static func check(
        _ source: UpdateSource,
        home: URL,
        environment: ToolEnvironment = .shared
    ) async throws -> UpdateCheckResult {
        switch source {
        case .macOS:
            let result = try await Shell.run("/usr/sbin/softwareupdate", ["--list"], timeout: 180)
            return .updates(SoftwareUpdateParser.parse(result.stdout))

        case .appStore:
            let apps = AppStoreCatalog.installedApps(in: [
                URL(fileURLWithPath: "/Applications"),
                home.appendingPathComponent("Applications"),
            ])
            return .updates(try await storeUpdates(for: apps))

        case .homebrew:
            guard await environment.locate("brew") != nil else { return .unavailable }
            _ = try? await environment.run("brew", ["update", "--quiet"], timeout: 300)
            let result = try await environment.run(
                "brew",
                ["outdated", "--json=v2"],
                extraEnvironment: ["HOMEBREW_NO_AUTO_UPDATE": "1"],
                timeout: 120
            )
            return .updates(try HomebrewParser.parse(Data(result.stdout.utf8)))

        case .npm:
            guard await environment.locate("npm") != nil else { return .unavailable }
            let result = try await environment.run("npm", ["outdated", "--global", "--json"], timeout: 120)
            return .updates(NodePackageParser.parse(Data(result.stdout.utf8), source: .npm))

        case .pnpm:
            guard await environment.locate("pnpm") != nil else { return .unavailable }
            let result = try await environment.run("pnpm", ["outdated", "--global", "--format", "json"], timeout: 120)
            return .updates(NodePackageParser.parse(Data(result.stdout.utf8), source: .pnpm))
        }
    }

    private static func storeUpdates(for apps: [InstalledStoreApp]) async throws -> [UpdateItem] {
        let region = Locale.current.region?.identifier.lowercased() ?? "us"
        let system = ProcessInfo.processInfo.operatingSystemVersion
        let systemVersion = "\(system.majorVersion).\(system.minorVersion).\(system.patchVersion)"
        let lookups = await concurrentMap(apps, limit: 6) { app -> Result<UpdateItem?, Error> in
            do {
                var listing = try await lookup(app.bundleIdentifier, country: region)
                if listing == nil, region != "us" {
                    listing = try await lookup(app.bundleIdentifier, country: "us")
                }
                return .success(listing.flatMap {
                    AppStoreCatalog.updateItem(for: app, listing: $0, systemVersion: systemVersion)
                })
            } catch {
                return .failure(error)
            }
        }
        let failures = lookups.compactMap { result -> Error? in
            if case .failure(let error) = result { return error }
            return nil
        }
        if let failure = failures.first, failures.count == apps.count { throw failure }
        return lookups.compactMap { try? $0.get() }.sorted { $0.name < $1.name }
    }

    private static let session = URLSession(configuration: .ephemeral)

    private static func lookup(_ bundleIdentifier: String, country: String) async throws -> StoreListing? {
        var components = URLComponents(string: "https://itunes.apple.com/lookup")!
        components.queryItems = [
            URLQueryItem(name: "bundleId", value: bundleIdentifier),
            URLQueryItem(name: "country", value: country),
            URLQueryItem(name: "entity", value: "macSoftware"),
        ]
        let request = URLRequest(url: components.url!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        let (data, _) = try await session.data(for: request)
        return AppStoreCatalog.parseLookup(data)
    }
}
