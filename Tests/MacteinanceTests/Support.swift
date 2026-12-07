import Foundation
@testable import MacteinanceCore

struct Sandbox {
    let url: URL

    init() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("macteinance-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let resolved = realpath(base.path, nil)
        defer { free(resolved) }
        url = URL(fileURLWithPath: String(cString: resolved!))
    }

    func remove() {
        try? FileManager.default.removeItem(at: url)
    }

    func path(_ relative: String) -> URL {
        url.appendingPathComponent(relative)
    }

    @discardableResult
    func directory(_ relative: String) throws -> URL {
        let target = path(relative)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        return target
    }

    @discardableResult
    func file(_ relative: String, bytes: Int) throws -> URL {
        let target = path(relative)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0xAB, count: bytes).write(to: target)
        return target
    }

    func exists(_ relative: String) -> Bool {
        (try? path(relative).checkResourceIsReachable()) ?? false
    }
}

func allocatedBytes(under root: URL) -> Int64 {
    var seen = Set<UInt64>()
    var total: Int64 = 0
    let enumerator = FileManager.default.enumerator(atPath: root.path)
    while let relative = enumerator?.nextObject() as? String {
        var info = stat()
        guard lstat(root.appendingPathComponent(relative).path, &info) == 0 else { continue }
        guard info.st_mode & S_IFMT != S_IFDIR else { continue }
        if info.st_nlink > 1, !seen.insert(info.st_ino).inserted { continue }
        total += Int64(info.st_blocks) * 512
    }
    return total
}

let megabyte = 1 << 20

func git(_ arguments: String..., in directory: URL) async throws {
    let result = try await Shell.run(
        "/usr/bin/git",
        ["-C", directory.path, "-c", "user.name=test", "-c", "user.email=test@example.com", "-c", "commit.gpgsign=false"] + arguments
    )
    guard result.succeeded else {
        throw ShellError.launchFailed("git \(arguments.joined(separator: " "))", result.failureMessage)
    }
}

let systemTools = ToolEnvironment(searchPath: "/usr/bin:/bin")
let noTools = ToolEnvironment(searchPath: "/nonexistent")
