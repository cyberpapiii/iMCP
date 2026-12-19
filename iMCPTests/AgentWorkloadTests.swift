import CryptoKit
import Foundation
import enum MCP.Value
import XCTest

@testable import iMCP

private struct FixtureService: Service {
    var tools: [Tool] {
        Tool(name: "fixture_read", description: "Read synthetic text", arguments: [ToolArgument.limit("Size")],
             annotations: .init(readOnlyHint: true, openWorldHint: false)) { input -> Value in
            let length = try ToolArgument.limit("Size")(input)
            return .object(["payload": .string(String(repeating: "sample ", count: length))])
        }
    }
}

final class AgentWorkloadTests: XCTestCase {
    @MainActor
    private func fixture(prompt: ApprovalPromptRecorder = ApprovalPromptRecorder()) async -> ServerNetworkManager {
        let entry = ServiceEntry(service: FixtureService(), kind: .utilities, enabledKey: "unused", defaultEnabled: true)
        let server = ServerNetworkManager(listener: nil, pairedClients: PairedClientStore(storage: InMemoryKeychainItem().pairedClientStorage), pairingCodes: PairingCodeIssuer(), entries: [entry], clock: .live, prompt: prompt.prompt)
        await server.setEnabled(true)
        await server.updateEnabledServices([entry.id])
        return server
    }

    func testLegacyWorkload() async throws {
        for count in [1, 4, 16, 32] {
            let server = await fixture()
            var clients: [LoopbackClient] = []
            defer { clients.forEach { $0.close() } }
            for _ in 0 ..< count {
                let client = try await LoopbackClient.connect(to: server)
                clients.append(client)
                try await client.authenticate(with: P256.Signing.PrivateKey())
                try await client.initialize()
                let catalog = try await client.request("tools/list")
                XCTAssertEqual((catalog["tools"] as? [[String: Any]])?.count, 1)
            }
            let start = DispatchTime.now().uptimeNanoseconds
            let durations = try await withThrowingTaskGroup(of: [UInt64].self) { group in
                for client in clients {
                    group.addTask {
                        var values: [UInt64] = []
                        for i in 0 ..< 24 {
                            let before = DispatchTime.now().uptimeNanoseconds
                            let result = try await client.request("tools/call", params: ["name": "fixture_read", "arguments": ["limit": i % 4 == 0 ? 500 : 1]])
                            values.append(DispatchTime.now().uptimeNanoseconds - before)
                            let blocks = try XCTUnwrap(result["content"] as? [[String: Any]])
                            let text = try XCTUnwrap(blocks.first?["text"] as? String)
                            XCTAssertEqual(text, "{\"payload\":\"" + String(repeating: "sample ", count: i % 4 == 0 ? 500 : 1) + "\"}")
                        }
                        return values
                    }
                }
                var all: [UInt64] = []
                for try await batch in group { all += batch }
                return all.sorted()
            }
            let elapsed = DispatchTime.now().uptimeNanoseconds - start
            let percentiles = [50,95,99].map { durations[(durations.count * $0 - 1) / 100] / 1000 }
            print("BENCH clients=\(count) calls=\(durations.count) p50/95/99_us=\(percentiles) rps=\(UInt64(durations.count)*1_000_000_000/elapsed)")
            let metrics = await server.metrics
            XCTAssertEqual(metrics.calls, count * 24)
            XCTAssertEqual(metrics.latency.reduce(0,+), metrics.calls)
            XCTAssertEqual(metrics.failed + metrics.busy + metrics.cancelled, 0)
            XCTAssertGreaterThan(metrics.payloadBytes, 0)
            XCTAssertTrue((1...count).contains(metrics.highWater))
            await server.setEnabled(false)
        }
    }
}

extension AgentWorkloadTests {
    private var modern: [String: Any] {
        ["_meta": ["io.modelcontextprotocol/protocolVersion": "2026-07-28",
                    "io.modelcontextprotocol/clientCapabilities": [String: Any](),
                    "io.modelcontextprotocol/clientInfo": ["name": "synthetic", "version": "1"]]]
    }

    func testStatelessDiscoveryAndCallsReuseTransportApproval() async throws {
        let prompt = ApprovalPromptRecorder()
        let server = await fixture(prompt: prompt)
        let client = try await LoopbackClient.connect(to: server)
        defer { client.close() }
        try await client.authenticate(with: P256.Signing.PrivateKey())
        let discovery = try await client.request("server/discover", params: modern)
        XCTAssertEqual(discovery["resultType"] as? String, "complete")
        XCTAssertEqual(discovery["cacheScope"] as? String, "private")
        let list = try await client.request("tools/list", params: modern)
        XCTAssertEqual(list["ttlMs"] as? Int, 5000)
        XCTAssertEqual(list["cacheScope"] as? String, "private")
        let call = try await client.request("tools/call", params: modern.merging(["name":"fixture_read"]) { _, new in new })
        XCTAssertEqual(call["resultType"] as? String, "complete")
        XCTAssertNotNil(call["content"])
        let prompts = await prompt.requests
        XCTAssertEqual(prompts.count, 1)
        XCTAssertEqual(prompts.first?.clientName, "synthetic")
    }

    func testFirstStatelessCallCanBeDeniedWithoutInitialize() async throws {
        let server = await fixture(prompt: ApprovalPromptRecorder(answer: .denied))
        let client = try await LoopbackClient.connect(to: server)
        defer { client.close() }
        try await client.authenticate(with: P256.Signing.PrivateKey())
        do {
            try await client.request("tools/call", params: modern.merging(["name": "fixture_read"]) { _, new in new })
            XCTFail("Denied tool ran")
        } catch let error as LoopbackClient.ReplyError {
            XCTAssertTrue(error.message.contains("denied"))
        }
        try await client.waitForClose()
    }
}

extension AgentWorkloadTests {
    func testSaturatedServiceLeavesRoomForOtherWork() throws {
        var budget = ExecutionBudget()
        let busy = UUID()
        for _ in 0 ..< 8 { try budget.begin(busy, .messages) }
        XCTAssertThrowsError(try budget.begin(busy, .utilities))
        let other = UUID()
        for _ in 0 ..< 2 { try budget.begin(other, .capture) }
        XCTAssertThrowsError(try budget.begin(UUID(), .capture))
        try budget.begin(other, .messages)
        budget.end(busy, .messages)
        try budget.begin(busy, .utilities)
        XCTAssertEqual(budget.active, 11)
    }

    func testSimultaneousClientsShareOnlyThePendingGrant() async throws {
        let activation = ServiceActivation()
        let gate = AsyncGate()
        let first = await activation.request { await gate.wait() }
        await gate.waitUntilWaiting()
        let second = await activation.request { throw ToolFailure("Duplicate grant") }
        await gate.open()
        try await first.value
        try await second.value
        do {
            try await activation.run { throw ToolFailure("New grant") }
            XCTFail("A completed grant was reused")
        } catch let failure as ToolFailure { XCTAssertEqual(failure.message, "New grant") }
    }
}

extension AgentWorkloadTests {
    func testRecorderCompletion() async throws {
        let done = RecordingCompletion()
        done.finish(true)
        try await done.wait(timeout: .seconds(1))
        let failed = RecordingCompletion()
        failed.finish(false)
        do { try await failed.wait(timeout: .seconds(1)); XCTFail() } catch is ToolFailure {}
        do { try await RecordingCompletion().wait(timeout: .zero); XCTFail() } catch is ToolFailure {}
        let task = Task { try await RecordingCompletion().wait(timeout: .seconds(20)) }
        task.cancel()
        do { try await task.value; XCTFail() } catch is CancellationError {}
    }
}

extension AgentWorkloadTests {
    func testRejectBeforeGrant() async throws {
        let tool = FixtureService().tools[0].preceded { throw ToolFailure("Attempted grant") }
        for input: [String: Value] in [["limti": 1], ["limit": "invalid"]] {
            do { _ = try await tool(input); XCTFail() } catch is ToolInputError {}
        }
        let entry = ServiceEntry(service: FixtureService(), kind: .utilities, enabledKey: "unused", defaultEnabled: true)
        XCTAssertThrowsError(try ToolCatalog(entries: [entry, entry]))
    }
}
