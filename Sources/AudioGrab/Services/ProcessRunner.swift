import Foundation

/// Runs a command-line tool, streaming its output line by line.
enum ProcessRunner {
    /// Runs `executable` and calls `onLine` for every line on stdout (`isError == false`)
    /// and stderr (`isError == true`). Cancelling the calling task terminates the process.
    static func run(
        executable: URL,
        arguments: [String],
        environment: [String: String],
        onLine: @escaping @Sendable (_ line: String, _ isError: Bool) async -> Void
    ) async throws -> Int32 {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr

        let exitStatus = AsyncStream<Int32> { continuation in
            process.terminationHandler = { finished in
                continuation.yield(finished.terminationStatus)
                continuation.finish()
            }
        }

        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try process.run()
            if Task.isCancelled { process.terminate() }

            async let out: Void = pump(stdout.fileHandleForReading, isError: false, onLine: onLine)
            async let err: Void = pump(stderr.fileHandleForReading, isError: true, onLine: onLine)
            await out
            await err

            var iterator = exitStatus.makeAsyncIterator()
            let status = await iterator.next() ?? -1
            try Task.checkCancellation()
            return status
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
    }

    /// Runs a tool to completion and returns everything it printed.
    static func capture(
        executable: URL,
        arguments: [String],
        environment: [String: String]
    ) async throws -> (status: Int32, output: String) {
        let buffer = LineBuffer()
        let status = try await run(executable: executable, arguments: arguments, environment: environment) { line, _ in
            await buffer.append(line)
        }
        return (status, await buffer.text)
    }

    private static func pump(
        _ handle: FileHandle,
        isError: Bool,
        onLine: @Sendable (String, Bool) async -> Void
    ) async {
        do {
            for try await line in handle.bytes.lines {
                await onLine(line, isError)
            }
        } catch {
            // The pipe closed early; whatever we read so far is all there is.
        }
    }
}

private actor LineBuffer {
    private var lines: [String] = []

    func append(_ line: String) { lines.append(line) }

    var text: String { lines.joined(separator: "\n") }
}
