import XCTest

@testable import iMCP

final class ShortcutsServiceTests: XCTestCase {
    func testOutputTextKeepsNonUTF8Bytes() throws {
        let url = temporaryDirectoryURL()
        try Data([0x68, 0xFF, 0x69]).write(to: url)

        XCTAssertEqual(shortcutOutputText(at: url), "h\u{FFFD}i")
    }

    func testOutputTextIsNilWhenFileIsMissing() {
        XCTAssertNil(shortcutOutputText(at: temporaryDirectoryURL()))
    }

    /// A pipe holds about 64 KB. Without a reader the child blocks on its
    /// write and never exits, so the child exiting is the regression test.
    func testDrainLetsAChildWriteMoreThanAPipeHolds() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "head -c 300000 /dev/zero >&2"]
        let pipe = Pipe()
        process.standardError = pipe
        _ = drain(pipe)
        defer { pipe.fileHandleForReading.readabilityHandler = nil }

        let exited = expectation(description: "child exits")
        process.terminationHandler = { _ in exited.fulfill() }
        try process.run()
        wait(for: [exited], timeout: 10)

        XCTAssertEqual(process.terminationStatus, 0)
    }

    /// The stand-in command exits before its last line is written, so a list
    /// built at exit is missing that line.
    func testListWaitsForOutputThatArrivesAfterTheCommandExits() async throws {
        let command = temporaryDirectoryURL()
        try "#!/bin/sh\necho First\n(sleep 0.5; echo Last) &\n".write(to: command, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: command.path)

        let service = ShortcutsService(shortcutsPath: command.path)
        let result = try await XCTUnwrap(service.tools.first { $0.name == "shortcuts_list" })([:])

        guard case .json(let data) = result else { return XCTFail("expected JSON") }
        XCTAssertEqual(try JSONDecoder().decode([String].self, from: data), ["First", "Last"])
    }

    func testWaitForOutputEndIsBounded() async {
        let pipe = Pipe()
        let buffer = drain(pipe)
        defer { pipe.fileHandleForReading.readabilityHandler = nil }

        let reached = await buffer.reachesEnd(within: .milliseconds(50))

        XCTAssertFalse(reached)
        withExtendedLifetime(pipe) {}
    }

    func testRetainedOutputBound() throws {
        let data = Data(repeating: 65, count: 2 * PipeBuffer.capacity)
        let buffer = PipeBuffer()
        buffer.append(data)
        buffer.append(data)
        XCTAssertEqual(buffer.value().count, PipeBuffer.capacity)
        XCTAssertTrue(buffer.truncated)
        let url = temporaryDirectoryURL()
        try data.write(to: url)
        XCTAssertTrue(try XCTUnwrap(shortcutOutputText(at: url)).hasSuffix("[output truncated at 1 MiB]"))
    }
}
