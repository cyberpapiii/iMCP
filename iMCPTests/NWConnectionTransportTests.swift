import CryptoKit
import MCP
import Network
import XCTest

@testable import iMCP

final class NWConnectionTransportTests: XCTestCase {
    private var client: LoopbackClient?
    private var transport: NWConnectionTransport?

    override func tearDown() async throws {
        await transport?.disconnect()
        client?.close()
        transport = nil
        client = nil
    }

    /// Fails the test instead of hanging forever if an operation never completes.
    private static let testDeadline: Duration = .seconds(5)

    // MARK: - Setup helpers

    private func makeConnectedPair(
        connectionID: UUID = UUID(),
        onClose: @escaping @Sendable () async -> Void = {}
    ) async throws -> (
        transport: NWConnectionTransport, client: LoopbackClient
    ) {
        let pair = try await LoopbackSocketPair.open(
            queue: DispatchQueue(label: "NWConnectionTransportTests"),
            deadline: Self.testDeadline
        )
        let client = LoopbackClient(connection: pair.client)
        self.client = client

        let transport = NWConnectionTransport(connection: pair.appEnd, connectionID: connectionID, onClose: onClose)
        self.transport = transport
        try await transport.connect()

        return (transport, client)
    }

    /// The first message the transport yields.
    private func firstMessage(from transport: NWConnectionTransport) async throws -> String {
        try await withDeadline(Self.testDeadline, throwing: NWError.posix(.ETIMEDOUT)) {
            for try await message in await transport.receive() {
                return String(decoding: message, as: UTF8.self)
            }
            throw NWError.posix(.ECONNRESET)
        }
    }

    /// Returns what the transport yielded once its stream ends. Finishing
    /// normally and throwing a transport error are both fine. Hanging is the
    /// failure mode.
    @discardableResult
    private func drain(_ transport: NWConnectionTransport) async throws -> [Data] {
        try await withDeadline(Self.testDeadline, throwing: NWError.posix(.ETIMEDOUT)) {
            var messages: [Data] = []
            do {
                for try await message in await transport.receive() {
                    messages.append(message)
                }
            } catch {}
            return messages
        }
    }

    private func assertSendThrows(
        _ transport: NWConnectionTransport,
        _ why: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        do {
            try await transport.send(Data("{}".utf8))
            XCTFail("send should throw: \(why)", file: file, line: line)
        } catch {}
    }

    /// The SDK `NetworkTransport.Heartbeat` wire format: four magic bytes
    /// followed by a little-endian millisecond timestamp, no newline.
    private static func heartbeatFrame() -> Data {
        var frame = Data([0xF0, 0x9F, 0x92, 0x93])
        let timestamp = UInt64(Date().timeIntervalSinceReferenceDate * 1000)
        withUnsafeBytes(of: timestamp) { frame.append(contentsOf: $0) }
        return frame
    }

    // MARK: - Framing

    func testYieldsEachNewlineDelimitedMessage() async throws {
        let (transport, client) = try await makeConnectedPair()

        try await client.send(Data("{\"a\":1}\n{\"b\":2}\n".utf8))

        let messages = try await withDeadline(Self.testDeadline, throwing: NWError.posix(.ETIMEDOUT)) {
            var messages: [Data] = []
            for try await message in await transport.receive() {
                messages.append(message)
                if messages.count == 2 { break }
            }
            return messages
        }

        XCTAssertEqual(String(decoding: messages[0], as: UTF8.self), "{\"a\":1}")
        XCTAssertEqual(String(decoding: messages[1], as: UTF8.self), "{\"b\":2}")
    }

    func testSendAppendsNewlineDelimiter() async throws {
        let (transport, client) = try await makeConnectedPair()

        _ = try await client.readChallenge()

        let payload = Data("{\"result\":\"ok\"}".utf8)
        try await transport.send(payload)

        let line = try await client.readLine()
        XCTAssertEqual(line, payload)
    }

    func testCoalescedHeartbeatAndMessageInOneWrite() async throws {
        let (transport, client) = try await makeConnectedPair()

        // Heartbeat and message go out in a single write, so they arrive in one
        // TCP read. The message must survive the heartbeat stripping.
        try await client.send(
            Self.heartbeatFrame() + Data("{\"coalesced\":true}\n".utf8)
        )

        let message = try await firstMessage(from: transport)
        XCTAssertEqual(message, "{\"coalesced\":true}")
    }

    func testSendsAuthChallengeOnConnect() async throws {
        let connectionID = UUID(uuidString: "00000000-0000-0000-0000-0000000000A1")!
        let (_, client) = try await makeConnectedPair(connectionID: connectionID)

        let challenge = try await client.readChallenge()
        XCTAssertEqual(challenge.connectionID, connectionID)
        XCTAssertEqual(challenge.nonce.count, AuthPreamble.nonceLength)
    }

    func testStripsAuthResponseBeforeMCPMessages() async throws {
        let connectionID = UUID(uuidString: "00000000-0000-0000-0000-0000000000B2")!
        let (transport, client) = try await makeConnectedPair(connectionID: connectionID)

        let challenge = try await client.readChallenge()

        let privateKey = P256.Signing.PrivateKey()
        let response = try AuthResponseFrame.sign(challenge: challenge, privateKey: privateKey)
        try await client.send(response.encode() + Data("{\"auth\":\"ok\"}\n".utf8))

        let message = try await firstMessage(from: transport)
        XCTAssertEqual(message, "{\"auth\":\"ok\"}")
    }

    /// Which responses are broken is `MessageFrameScannerTests`' business.
    func testClosesOnABrokenAuthResponseWithoutScanningLeftoverMCP() async throws {
        let connectionID = UUID(uuidString: "00000000-0000-0000-0000-0000000000C3")!
        let (transport, client) = try await makeConnectedPair(connectionID: connectionID)

        let challenge = try await client.readChallenge()
        let response = try AuthResponseFrame.sign(
            challenge: challenge,
            privateKey: P256.Signing.PrivateKey()
        )

        var wire = response.encode()
        wire.append(20)
        wire.append(Data(repeating: 0x41, count: 20))
        try await client.send(wire + Data("{\"leftover\":true}\n".utf8))

        let messages = try await drain(transport)
        XCTAssertEqual(messages, [], "leftover MCP must not be scanned after a broken response")
    }

    // MARK: - Lifecycle

    func testPeerCloseFinishesReceiveStream() async throws {
        let (transport, client) = try await makeConnectedPair()

        client.close()

        try await drain(transport)
    }

    func testPeerCloseCancelsTheConnection() async throws {
        let (transport, client) = try await makeConnectedPair()

        // Half-close: the peer sends FIN but still reads, so writes to it
        // succeed unless the transport itself cancelled the connection.
        client.connection.send(
            content: nil,
            contentContext: .finalMessage,
            isComplete: true,
            completion: .idempotent
        )
        try await drain(transport)

        // A half-closed socket must not stay open behind a finished stream:
        // the session is only reclaimed once the connection is cancelled.
        await assertSendThrows(transport, "the peer closed")
    }

    /// The owner learns of a close from the transport itself, once, whichever
    /// end closed.
    func testPeerCloseIsReportedOnce() async throws {
        let closes = Counter()
        let closed = AsyncGate()
        await closed.open()
        let (transport, client) = try await makeConnectedPair(onClose: {
            closes.increment()
            await closed.wait()
        })

        client.close()
        try await withDeadline(Self.testDeadline, throwing: NWError.posix(.ETIMEDOUT)) {
            await closed.waitUntilWaiting(count: 1)
        }
        await transport.disconnect()
        XCTAssertEqual(closes.value, 1)
    }

    func testDisconnectIsReportedOnceAndStopsSends() async throws {
        let closes = Counter()
        let (transport, _) = try await makeConnectedPair(onClose: { closes.increment() })

        await transport.disconnect()
        await transport.disconnect()

        XCTAssertEqual(closes.value, 1)
        await assertSendThrows(transport, "disconnected")
    }

    func testConnectTwiceThrows() async throws {
        let (transport, _) = try await makeConnectedPair()

        do {
            try await transport.connect()
            XCTFail("second connect should throw")
        } catch {}
    }

    /// Starts connecting to an address the parameters do not allow, which
    /// parks the connection in `.waiting`: a connect that never gets there.
    private func makeStalledTransport() async throws -> (
        connection: NWConnection, transport: NWConnectionTransport, connecting: Task<Void, Error>
    ) {
        let connection = NWConnection(
            host: NWEndpoint.Host("203.0.113.1"),
            port: 9,
            using: WireContract.loopbackParameters()
        )
        let transport = NWConnectionTransport(connection: connection, connectionID: UUID())
        self.transport = transport
        let connecting = Task { try await transport.connect() }
        try await waitUntil {
            if case .waiting = connection.state { true } else { false }
        }
        return (connection, transport, connecting)
    }

    func testAConnectionCancelledWhileConnectingThrows() async throws {
        let (connection, _, connecting) = try await makeStalledTransport()
        connection.cancel()

        do {
            try await withDeadline(Self.testDeadline, throwing: NWError.posix(.ETIMEDOUT)) {
                try await connecting.value
            }
            XCTFail("connect should throw")
        } catch {
            XCTAssertEqual(error as? MCPError, .internalError("Connection cancelled"))
        }
    }

    func testOverflowDisconnectsConnection() async throws {
        let (transport, client) = try await makeConnectedPair()

        try await client.send(Data(repeating: 0x41, count: 1_048_576 + 1))

        try await drain(transport)

        await assertSendThrows(transport, "an overflow disconnects")
    }

    func testDisconnectDuringConnectStopsTransport() async throws {
        let (_, transport, connecting) = try await makeStalledTransport()
        await transport.disconnect()

        // connect() must resolve promptly. Throwing on cancellation and
        // returning through the disconnect-during-connect guard are both fine.
        // Hanging is the failure mode.
        _ = try await withDeadline(Self.testDeadline, throwing: NWError.posix(.ETIMEDOUT)) {
            try? await connecting.value
        }

        await assertSendThrows(transport, "disconnected")
    }
}
