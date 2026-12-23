import Foundation
import OSLog

private let log = Logger.service("shortcuts")

final class PipeBuffer: @unchecked Sendable {
    private let lock = NSLock()
    static let capacity = 1024 * 1024
    private var data = Data()
    private var overflow = false
    private var ended = false
    private var onEnd: (@Sendable () -> Void)?
    var truncated: Bool { lock.withLock { overflow } }

    func append(_ newData: Data) {
        lock.withLock {
            let remaining = Self.capacity - data.count
            if newData.count > remaining { overflow = true }
            data.append(newData.prefix(remaining))
        }
    }

    func value() -> Data {
        lock.withLock { data }
    }

    func end() {
        let notify = lock.withLock {
            ended = true
            defer { onEnd = nil }
            return onEnd
        }
        notify?()
    }

    /// Whether the pipe reached its end within `limit`. A child's exit does
    /// not mean its output has all been read. The wait is bounded because a
    /// process the child left running can hold the pipe open.
    func reachesEnd(within limit: Duration) async -> Bool {
        let reached: Void? = try? await withDeadline(limit, throwing: CancellationError()) { report in
            let alreadyEnded = lock.withLock {
                if !ended { onEnd = { report(.success(())) } }
                return ended
            }
            if alreadyEnded { report(.success(())) }
        }
        return reached != nil
    }
}

/// Collects a pipe's output as it arrives. A child that writes more than a
/// pipe holds (about 64 KB) blocks until someone reads, so reading only
/// after exit can hang it forever.
func drain(_ pipe: Pipe) -> PipeBuffer {
    let buffer = PipeBuffer()
    pipe.fileHandleForReading.readabilityHandler = { handle in
        let data = handle.availableData
        if data.isEmpty {
            handle.readabilityHandler = nil
            buffer.end()
        } else {
            buffer.append(data)
        }
    }
    return buffer
}

/// The shortcut has already run by the time this is read, so nothing here
/// may throw: a missing file means no output, and bytes that are not UTF-8
/// are kept with replacement characters rather than reported as a failure.
func shortcutOutputText(at url: URL) -> String? {
    guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
    defer { try? file.close() }
    guard let bytes = try? file.read(upToCount: PipeBuffer.capacity + 1) else { return nil }
    let text = String(decoding: bytes.prefix(PipeBuffer.capacity), as: UTF8.self)
    return bytes.count > PipeBuffer.capacity ? text + "\n[output truncated at 1 MiB]" : text
}

final class ShortcutsService: Service {
    static let shared = ShortcutsService()

    private let shortcutsPath: String
    private let executionTimeout: Duration = .seconds(300)
    private let listTimeout: Duration = .seconds(60)
    private let outputEndTimeout: Duration = .seconds(2)

    init(shortcutsPath: String = "/usr/bin/shortcuts") {
        self.shortcutsPath = shortcutsPath
    }

    private static let name = ToolArgument.required(
        "name",
        description: "Exact name of the shortcut, as listed by shortcuts_list"
    )
    private static let input = ToolArgument.string(
        "input",
        description: "Text passed to the shortcut as its input"
    )

    var tools: [Tool] {
        Tool(
            name: "shortcuts_list",
            description: "List the names of every shortcut installed on this Mac",
            arguments: [],
            annotations: .init(
                title: "List Shortcuts",
                readOnlyHint: true,
                openWorldHint: false
            )
        ) { _ in
            try await self.listShortcuts()
        }

        Tool(
            name: "shortcuts_run",
            description:
                "Run a shortcut by name and return its text output. Fails if the shortcut runs longer than \(executionTimeout.components.seconds / 60) minutes.",
            arguments: [Self.name, Self.input],
            annotations: .init(
                title: "Run Shortcut",
                readOnlyHint: false,
                destructiveHint: true,
                openWorldHint: true
            )
        ) { arguments in
            try await self.runShortcut(name: try Self.name(arguments), input: try Self.input(arguments))
        }.taskOptional()
    }

    /// Runs the `shortcuts` command and returns what it printed. `subject`
    /// names the run in the log and in the failure a client reads. `complete`
    /// is false when the output did not end soon after the command exited.
    private func shortcuts(
        _ arguments: [String],
        subject: String,
        within limit: Duration,
        timeoutError: ToolFailure
    ) async throws -> (output: PipeBuffer, complete: Bool) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: shortcutsPath)
        process.arguments = arguments

        let outputPipe = Pipe()
        let errorPipe = Pipe()
        process.standardOutput = outputPipe
        process.standardError = errorPipe
        let outputBuffer = drain(outputPipe)
        let errorBuffer = drain(errorPipe)
        defer {
            for handle in [outputPipe.fileHandleForReading, errorPipe.fileHandleForReading] {
                handle.readabilityHandler = nil
                handle.closeFile()
            }
        }
        let stderr = { String(data: errorBuffer.value(), encoding: .utf8) ?? "Unknown error" }

        do {
            try await withTaskCancellationHandler {
                try Task.checkCancellation()
                try await withDeadline(
                    limit,
                    throwing: timeoutError,
                    onTimeout: {
                        if process.isRunning { process.terminate() }
                    }
                ) { report in
                    process.terminationHandler = { _ in report(.success(())) }
                    do {
                        try Task.checkCancellation()
                        try process.run()
                        if Task.isCancelled && process.isRunning { process.terminate() }
                    } catch {
                        report(.failure(error))
                        return
                    }
                    if !process.isRunning {
                        report(.success(()))
                    }
                }
            } onCancel: {
                if process.isRunning { process.terminate() }
            }
            try Task.checkCancellation()
        } catch {
            if !errorBuffer.value().isEmpty {
                log.error("\(subject) stderr: \(stderr())")
            }
            log.error("Failed to run \(subject): \(error.localizedDescription)")
            throw error
        }

        guard process.terminationStatus == 0 else {
            _ = await errorBuffer.reachesEnd(within: outputEndTimeout)
            log.error("\(subject) failed: \(stderr())")
            throw ToolFailure("\(subject) failed. See iMCP logs for details.")
        }
        return (outputBuffer, await outputBuffer.reachesEnd(within: outputEndTimeout))
    }

    private func listShortcuts() async throws -> Value {
        let (printed, complete) = try await shortcuts(
            ["list"],
            subject: "shortcuts list",
            within: listTimeout,
            timeoutError: ToolFailure("shortcuts list timed out after \(listTimeout.components.seconds) seconds")
        )

        guard complete else { throw ToolFailure("The shortcut list did not finish. Try again.") }
        guard !printed.truncated else { throw ToolFailure("Shortcut list exceeds 1 MiB.") }
        guard let output = String(data: printed.value(), encoding: .utf8) else {
            return .array([])
        }

        let shortcuts =
            output
            .split(separator: "\n")
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        log.info("Found \(shortcuts.count) shortcuts")

        return .array(shortcuts.map { .string($0) })
    }

    private func runShortcut(name: String, input: String?) async throws -> Value {
        log.info("Running shortcut: \(name)")

        guard !name.hasPrefix("-") else {
            throw ToolInputError("Shortcut name must not start with -")
        }

        let tempDir = FileManager.default.temporaryDirectory
        let outputFileURL = tempDir.appendingPathComponent("shortcut_output_\(UUID().uuidString).txt")

        var arguments = ["run", name, "--output-path", outputFileURL.path]
        var inputFileURL: URL?

        if let input = input {
            let inputURL = tempDir.appendingPathComponent("shortcut_input_\(UUID().uuidString).txt")
            try input.write(to: inputURL, atomically: true, encoding: .utf8)
            arguments.append(contentsOf: ["--input-path", inputURL.path])
            inputFileURL = inputURL
        }

        defer {
            if let inputURL = inputFileURL {
                try? FileManager.default.removeItem(at: inputURL)
            }
            try? FileManager.default.removeItem(at: outputFileURL)
        }

        _ = try await shortcuts(
            arguments,
            subject: "Shortcut '\(name)'",
            within: executionTimeout,
            timeoutError: ToolFailure(
                "Shortcut '\(name)' timed out after \(executionTimeout.components.seconds / 60) minutes"
            )
        )

        let output = shortcutOutputText(at: outputFileURL)

        log.info("Shortcut '\(name)' completed successfully")

        if let output = output, !output.isEmpty {
            return .object([
                "success": .bool(true),
                "shortcut": .string(name),
                "output": .string(output),
            ])
        }

        return .object([
            "success": .bool(true),
            "shortcut": .string(name),
        ])
    }
}
