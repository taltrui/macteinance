import Foundation

public struct CommandResult: Sendable {
    public let status: Int32
    public let stdout: String
    public let stderr: String

    public var succeeded: Bool { status == 0 }

    public var failureMessage: String {
        let message = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        return message.isEmpty ? stdout.trimmingCharacters(in: .whitespacesAndNewlines) : message
    }
}

public enum ShellError: LocalizedError {
    case toolNotFound(String)
    case launchFailed(String, String)

    public var errorDescription: String? {
        switch self {
        case .toolNotFound(let tool): "\(tool) is not installed"
        case .launchFailed(let executable, let reason): "Could not launch \(executable): \(reason)"
        }
    }
}

private final class OutputBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func append(_ chunk: Data) {
        lock.withLock { data.append(chunk) }
    }

    func text() -> String {
        lock.withLock { String(decoding: data, as: UTF8.self) }
    }
}

private final class Launch: @unchecked Sendable {
    let process = Process()
    private let lock = NSLock()
    private var cancelled = false

    func cancel() {
        lock.withLock { cancelled = true }
        terminateIfRunning()
    }

    func terminateIfRunning() {
        if process.isRunning { process.terminate() }
    }

    func start(_ executable: String) throws {
        do {
            try process.run()
        } catch {
            throw ShellError.launchFailed(executable, error.localizedDescription)
        }
        if lock.withLock({ cancelled }) { terminateIfRunning() }
    }
}

public enum Shell {
    public static func run(
        _ executable: String,
        _ arguments: [String] = [],
        currentDirectory: URL? = nil,
        environment: [String: String]? = nil,
        timeout: TimeInterval? = nil
    ) async throws -> CommandResult {
        let launch = Launch()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<CommandResult, Error>) in
                DispatchQueue.global(qos: .userInitiated).async {
                    let process = launch.process
                    let stdoutPipe = Pipe()
                    let stderrPipe = Pipe()
                    process.executableURL = URL(fileURLWithPath: executable)
                    process.arguments = arguments
                    process.currentDirectoryURL = currentDirectory
                    if let environment { process.environment = environment }
                    process.standardInput = FileHandle.nullDevice
                    process.standardOutput = stdoutPipe
                    process.standardError = stderrPipe
                    do {
                        try launch.start(executable)
                    } catch {
                        continuation.resume(throwing: error)
                        return
                    }
                    let stdoutBuffer = OutputBuffer()
                    let stderrBuffer = OutputBuffer()
                    let stdoutHandle = stdoutPipe.fileHandleForReading
                    let stderrHandle = stderrPipe.fileHandleForReading
                    let readers = DispatchGroup()
                    DispatchQueue.global(qos: .userInitiated).async(group: readers) {
                        stdoutBuffer.append(stdoutHandle.readDataToEndOfFile())
                    }
                    DispatchQueue.global(qos: .userInitiated).async(group: readers) {
                        stderrBuffer.append(stderrHandle.readDataToEndOfFile())
                    }
                    if let timeout {
                        DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { launch.terminateIfRunning() }
                    }
                    process.waitUntilExit()
                    readers.wait()
                    continuation.resume(returning: CommandResult(
                        status: process.terminationStatus,
                        stdout: stdoutBuffer.text(),
                        stderr: stderrBuffer.text()
                    ))
                }
            }
        } onCancel: {
            launch.cancel()
        }
    }

    public static func stream(
        _ executable: String,
        _ arguments: [String] = [],
        environment: [String: String]? = nil,
        onOutput: @escaping @Sendable (String) -> Void
    ) async throws -> Int32 {
        let launch = Launch()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Int32, Error>) in
                DispatchQueue.global(qos: .userInitiated).async {
                    let process = launch.process
                    let pipe = Pipe()
                    process.executableURL = URL(fileURLWithPath: executable)
                    process.arguments = arguments
                    if let environment { process.environment = environment }
                    process.standardInput = FileHandle.nullDevice
                    process.standardOutput = pipe
                    process.standardError = pipe
                    do {
                        try launch.start(executable)
                    } catch {
                        continuation.resume(throwing: error)
                        return
                    }
                    let handle = pipe.fileHandleForReading
                    while true {
                        let chunk = handle.availableData
                        if chunk.isEmpty { break }
                        onOutput(String(decoding: chunk, as: UTF8.self))
                    }
                    process.waitUntilExit()
                    continuation.resume(returning: process.terminationStatus)
                }
            }
        } onCancel: {
            launch.cancel()
        }
    }
}
