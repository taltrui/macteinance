import Foundation

public actor ToolEnvironment {
    public static let shared = ToolEnvironment()

    static let fallbackSearchPath = "/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"

    private let fixedSearchPath: String?
    private var searchPathTask: Task<String, Never>?

    public init(searchPath: String? = nil) {
        fixedSearchPath = searchPath
    }

    public func searchPath() async -> String {
        if let fixedSearchPath { return fixedSearchPath }
        if let searchPathTask { return await searchPathTask.value }
        let task = Task { await Self.resolveSearchPath() }
        searchPathTask = task
        return await task.value
    }

    public func locate(_ tool: String) async -> String? {
        if tool.hasPrefix("/") {
            return FileManager.default.isExecutableFile(atPath: tool) ? tool : nil
        }
        for directory in await searchPath().split(separator: ":") {
            let candidate = "\(directory)/\(tool)"
            if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
        }
        return nil
    }

    public func environment(adding extra: [String: String] = [:]) async -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = await searchPath()
        environment["NO_COLOR"] = "1"
        environment["HOMEBREW_NO_COLOR"] = "1"
        environment["HOMEBREW_NO_ENV_HINTS"] = "1"
        environment["GIT_OPTIONAL_LOCKS"] = "0"
        environment.merge(extra) { _, new in new }
        return environment
    }

    public func run(
        _ tool: String,
        _ arguments: [String],
        extraEnvironment: [String: String] = [:],
        timeout: TimeInterval? = nil
    ) async throws -> CommandResult {
        guard let executable = await locate(tool) else { throw ShellError.toolNotFound(tool) }
        return try await Shell.run(
            executable,
            arguments,
            environment: await environment(adding: extraEnvironment),
            timeout: timeout
        )
    }

    public func stream(
        _ tool: String,
        _ arguments: [String],
        extraEnvironment: [String: String] = [:],
        onOutput: @escaping @Sendable (String) -> Void
    ) async throws -> Int32 {
        guard let executable = await locate(tool) else { throw ShellError.toolNotFound(tool) }
        return try await Shell.stream(
            executable,
            arguments,
            environment: await environment(adding: extraEnvironment),
            onOutput: onOutput
        )
    }

    private static func resolveSearchPath() async -> String {
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        let script = "printf '__PATH_BEGIN__%s__PATH_END__' \"$PATH\""
        guard
            let output = try? await Shell.run(shell, ["-ilc", script], timeout: 10).stdout,
            let begin = output.range(of: "__PATH_BEGIN__"),
            let end = output.range(of: "__PATH_END__", range: begin.upperBound..<output.endIndex),
            begin.upperBound < end.lowerBound
        else { return fallbackSearchPath }
        return "\(output[begin.upperBound..<end.lowerBound]):\(fallbackSearchPath)"
    }
}

public func concurrentMap<Element: Sendable, Output: Sendable>(
    _ elements: [Element],
    limit: Int,
    _ transform: @escaping @Sendable (Element) async -> Output
) async -> [Output] {
    await withTaskGroup(of: (Int, Output).self) { group in
        var outputs = [Output?](repeating: nil, count: elements.count)
        var next = 0
        while next < min(limit, elements.count) {
            let index = next
            group.addTask { (index, await transform(elements[index])) }
            next += 1
        }
        while let (index, output) = await group.next() {
            outputs[index] = output
            if next < elements.count {
                let index = next
                group.addTask { (index, await transform(elements[index])) }
                next += 1
            }
        }
        return outputs.compactMap { $0 }
    }
}
