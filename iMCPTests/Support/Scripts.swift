import Foundation
import XCTest

/// The repository's `Scripts/`, for the tests that tie them to the app.
enum Scripts {
    static let repository = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
    static let directory = repository.appendingPathComponent("Scripts", isDirectory: true)

    /// Runs `command` in a bash that has sourced `Scripts/lib/imcp.sh`, which
    /// only defines things, and returns its output.
    static func bash(_ command: String, environment: [String: String] = [:]) throws -> String {
        let output = try run(
            "/bin/bash",
            ["-c", "set -euo pipefail; source \"$1/lib/imcp.sh\"; \(command)", "bash", directory.path],
            environment: environment
        )
        return String(decoding: output, as: UTF8.self)
    }

    /// Runs `source` with the artifact module loaded as `artifacts`, by path
    /// and isolated, the way the LLDB capture loads it.
    static func artifactsPython(_ source: String, _ arguments: [String]) throws -> Data {
        let load = """
            import importlib.util, json, os, sys
            spec = importlib.util.spec_from_file_location("artifacts", sys.argv[1])
            artifacts = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(artifacts)

            """
        let module = directory.appendingPathComponent("find_my_people_artifacts.py").path
        // -B: no __pycache__ in the repository.
        return try run("/usr/bin/python3", ["-I", "-B", "-c", load + source, module] + arguments)
    }

    private static func run(
        _ executable: String,
        _ arguments: [String],
        environment: [String: String] = [:]
    ) throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        // Not the test host's own environment, whose DYLD_ variables would
        // load the test bundle's libraries into the child.
        process.environment = ["HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
            .merging(environment) { $1 }
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, "\(executable) failed")
        return data
    }
}
