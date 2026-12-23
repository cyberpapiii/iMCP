import Foundation
import XCTest

@testable import iMCP

/// Names that plists, the project file, and the shell scripts repeat because
/// they cannot read the Swift ones. The host app is the built bundle.
final class PackagingContractTests: XCTestCase {
    private let bundle = Bundle.main

    private func agentPlist() throws -> [String: Any] {
        let url = bundle.bundleURL.appendingPathComponent(
            "Contents/Library/LaunchAgents/\(AlwaysOnService.agentPlistName)"
        )
        let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil)
        return try XCTUnwrap(plist as? [String: Any])
    }

    private func matches(of pattern: String, in path: String) throws -> [String] {
        let source = try String(contentsOf: Scripts.repository.appendingPathComponent(path), encoding: .utf8)
        return try NSRegularExpression(pattern: pattern)
            .matches(in: source, range: NSRange(source.startIndex..., in: source))
            .map { String(source[Range($0.range(at: 1), in: source)!]) }
    }

    /// The Release id is compiled out of this build, so both are read from
    /// source.
    func testBothBundleIDsMatchTheProjectAndTheLaunchAgent() throws {
        let swift = try matches(of: #"appBundleIdentifier = "([^"]+)""#, in: "Shared/WireContract.swift")
        XCTAssertEqual(swift.count, 2)
        XCTAssertEqual(swift.first, WireContract.appBundleIdentifier)
        XCTAssertEqual(
            try matches(
                of: #"PRODUCT_BUNDLE_IDENTIFIER = "([^"]+)\$\(IMCP_TEST_SUFFIX\)""#,
                in: "iMCP.xcodeproj/project.pbxproj"
            ),
            swift,
            "Debug, then Release"
        )
        XCTAssertEqual(try agentPlist()["AssociatedBundleIdentifiers"] as? [String], swift)
    }

    func testTheAppDeclaresTheBonjourServiceItAdvertises() {
        XCTAssertEqual(
            bundle.object(forInfoDictionaryKey: "NSBonjourServices") as? [String],
            [WireContract.serviceType]
        )
    }

    func testTheScriptsAndTheLaunchAgentNameTheEmbeddedExecutables() throws {
        let program = try XCTUnwrap(agentPlist()["BundleProgram"] as? String)
        let executables = [
            try XCTUnwrap(bundle.executablePath),
            bundle.imcpServerPath,
            bundle.bundleURL.appendingPathComponent(program).path,
        ]
        for path in executables {
            XCTAssertTrue(FileManager.default.isExecutableFile(atPath: path), path)
        }
        let scripts = try Scripts.bash(
            #"printf '%s\n' "$APP_EXECUTABLE" "$CLI_EXECUTABLE" "$WATCHDOG_EXECUTABLE""#,
            environment: ["IMCP_INSTALL_APP": bundle.bundlePath]
        )
        XCTAssertEqual(scripts.split(separator: "\n").map(String.init), executables)
    }
}
