import Foundation

public struct Worktree: Sendable, Identifiable, Hashable {
    public let path: String
    public let head: String
    public let branch: String?
    public let isMain: Bool
    public let isBare: Bool
    public let lockReason: String?
    public let prunableReason: String?

    public var id: String { path }
    public var name: String { (path as NSString).lastPathComponent }
    public var isLocked: Bool { lockReason != nil }
    public var isPrunable: Bool { prunableReason != nil }
}

public struct WorktreeStatus: Sendable, Hashable {
    public let changedFiles: Int
    public let upstream: String?
    public let ahead: Int
    public let behind: Int
    public let lastCommit: Date?
}

public struct GitRepository: Sendable, Identifiable {
    public let root: String
    public let worktrees: [Worktree]

    public var id: String { root }
    public var name: String { (root as NSString).lastPathComponent }
    public var main: Worktree? { worktrees.first(where: \.isMain) }
    public var linked: [Worktree] { worktrees.filter { !$0.isMain } }
}

public struct WorktreeRemoval: Sendable, Identifiable {
    public let worktree: Worktree
    public let error: String?

    public var id: String { worktree.path }
    public var succeeded: Bool { error == nil }
}

public enum WorktreeParser {
    public static func parseList(_ porcelain: String) -> [Worktree] {
        var worktrees: [Worktree] = []
        for block in porcelain.components(separatedBy: "\n\n") {
            var path: String?
            var head = ""
            var branch: String?
            var bare = false
            var lockReason: String?
            var prunableReason: String?
            for line in block.split(separator: "\n") {
                let parts = line.split(separator: " ", maxSplits: 1)
                let value = parts.count > 1 ? String(parts[1]) : ""
                switch parts.first {
                case "worktree": path = value
                case "HEAD": head = value
                case "branch": branch = value.hasPrefix("refs/heads/") ? String(value.dropFirst(11)) : value
                case "bare": bare = true
                case "locked": lockReason = value
                case "prunable": prunableReason = value
                default: break
                }
            }
            guard let path else { continue }
            worktrees.append(Worktree(
                path: path,
                head: head,
                branch: branch,
                isMain: worktrees.isEmpty,
                isBare: bare,
                lockReason: lockReason,
                prunableReason: prunableReason
            ))
        }
        return worktrees
    }

    public static func parseStatus(_ output: String, lastCommit: Date?) -> WorktreeStatus {
        var changed = 0
        var upstream: String?
        var ahead = 0
        var behind = 0
        for line in output.split(separator: "\n") {
            if line.hasPrefix("# branch.upstream ") {
                upstream = String(line.dropFirst("# branch.upstream ".count))
            } else if line.hasPrefix("# branch.ab ") {
                let counts = line.dropFirst("# branch.ab ".count).split(separator: " ")
                if counts.count == 2 {
                    ahead = Int(counts[0].dropFirst()) ?? 0
                    behind = Int(counts[1].dropFirst()) ?? 0
                }
            } else if !line.hasPrefix("#") {
                changed += 1
            }
        }
        return WorktreeStatus(changedFiles: changed, upstream: upstream, ahead: ahead, behind: behind, lastCommit: lastCommit)
    }
}

public enum RepositoryFinder {
    static let skippedDirectoryNames: Set<String> = [
        "node_modules", "Library", "Applications", "Music", "Movies", "Pictures", "Public",
        "Pods", "DerivedData", "build", "dist", "vendor", "target",
    ]

    private enum Probe {
        case repository(commonDirectory: String)
        case opaque
        case plain
    }

    public static func findRepositories(in roots: [URL], maxDepth: Int = 5) -> [String] {
        var workingDirectories: [String: String] = [:]
        var queue = roots.map { (directory: $0, depth: 0) }
        var cursor = 0
        while cursor < queue.count {
            let (directory, depth) = queue[cursor]
            cursor += 1
            switch probe(directory) {
            case .repository(let commonDirectory):
                if workingDirectories[commonDirectory] == nil { workingDirectories[commonDirectory] = directory.path }
                continue
            case .opaque:
                continue
            case .plain:
                break
            }
            guard depth < maxDepth else { continue }
            let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey]
            let children = (try? FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: keys,
                options: [.skipsHiddenFiles]
            )) ?? []
            for child in children where !skippedDirectoryNames.contains(child.lastPathComponent) {
                guard
                    let values = try? child.resourceValues(forKeys: Set(keys)),
                    values.isDirectory == true,
                    values.isSymbolicLink != true,
                    values.isPackage != true
                else { continue }
                queue.append((child, depth + 1))
            }
        }
        return workingDirectories.values.sorted()
    }

    private static func probe(_ directory: URL) -> Probe {
        let manager = FileManager.default
        let gitPath = directory.appendingPathComponent(".git").path
        var isDirectory: ObjCBool = false
        if manager.fileExists(atPath: gitPath, isDirectory: &isDirectory) {
            if isDirectory.boolValue {
                return .repository(commonDirectory: URL(fileURLWithPath: gitPath).standardizedFileURL.path)
            }
            guard let common = commonDirectory(gitFile: gitPath, worktree: directory) else { return .opaque }
            return .repository(commonDirectory: common)
        }
        let isBare = manager.fileExists(atPath: directory.appendingPathComponent("HEAD").path)
            && manager.fileExists(atPath: directory.appendingPathComponent("objects").path)
            && manager.fileExists(atPath: directory.appendingPathComponent("refs").path)
        return isBare ? .repository(commonDirectory: directory.standardizedFileURL.path) : .plain
    }

    private static func commonDirectory(gitFile: String, worktree: URL) -> String? {
        guard
            let content = try? String(contentsOfFile: gitFile, encoding: .utf8),
            content.hasPrefix("gitdir: ")
        else { return nil }
        let pointer = content.dropFirst("gitdir: ".count).trimmingCharacters(in: .whitespacesAndNewlines)
        let gitDirectory = pointer.hasPrefix("/")
            ? URL(fileURLWithPath: pointer)
            : worktree.appendingPathComponent(pointer)
        guard
            let relative = try? String(contentsOf: gitDirectory.appendingPathComponent("commondir"), encoding: .utf8)
        else { return nil }
        let trimmed = relative.trimmingCharacters(in: .whitespacesAndNewlines)
        let common = trimmed.hasPrefix("/") ? URL(fileURLWithPath: trimmed) : gitDirectory.appendingPathComponent(trimmed)
        return common.standardizedFileURL.path
    }
}

public enum GitWorktrees {
    public static func repositories(
        roots: [URL],
        maxDepth: Int = 5,
        environment: ToolEnvironment = .shared
    ) async -> [GitRepository] {
        let directories = RepositoryFinder.findRepositories(in: roots, maxDepth: maxDepth)
        let repositories = await concurrentMap(directories, limit: 6) { directory -> GitRepository? in
            guard
                let result = try? await environment.run("git", ["-C", directory, "worktree", "list", "--porcelain"], timeout: 30),
                result.succeeded
            else { return nil }
            let worktrees = WorktreeParser.parseList(result.stdout)
            guard let main = worktrees.first else { return nil }
            return GitRepository(root: main.path, worktrees: worktrees)
        }
        var seen = Set<String>()
        return repositories
            .compactMap { $0 }
            .filter { seen.insert($0.root).inserted }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    public static func status(of worktree: Worktree, environment: ToolEnvironment = .shared) async -> WorktreeStatus? {
        guard !worktree.isBare, FileManager.default.fileExists(atPath: worktree.path) else { return nil }
        guard
            let status = try? await environment.run(
                "git",
                ["-C", worktree.path, "status", "--porcelain=v2", "--branch"],
                timeout: 120
            ),
            status.succeeded
        else { return nil }
        let log = try? await environment.run("git", ["-C", worktree.path, "log", "-1", "--format=%ct"], timeout: 30)
        let timestamp = log.flatMap { TimeInterval($0.stdout.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return WorktreeParser.parseStatus(status.stdout, lastCommit: timestamp.map(Date.init(timeIntervalSince1970:)))
    }

    public static func remove(
        _ worktree: Worktree,
        from repository: GitRepository,
        force: Bool,
        environment: ToolEnvironment = .shared
    ) async -> WorktreeRemoval {
        guard !worktree.isMain else {
            return WorktreeRemoval(worktree: worktree, error: "The main working tree cannot be removed")
        }
        var arguments = ["-C", repository.root, "worktree", "remove"]
        if force { arguments.append("--force") }
        if force, worktree.isLocked { arguments.append("--force") }
        arguments.append(worktree.path)
        do {
            let result = try await environment.run("git", arguments, timeout: 900)
            return WorktreeRemoval(worktree: worktree, error: result.succeeded ? nil : result.failureMessage)
        } catch {
            return WorktreeRemoval(worktree: worktree, error: error.localizedDescription)
        }
    }
}
