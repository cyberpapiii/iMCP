import Foundation
import MCP
import Network
import OSLog

/// What a connection reports to whoever owns its session.
struct ConnectionHooks: Sendable {
    /// Awaited before any later frame from the client reaches the SDK.
    let authResponse: @Sendable (AuthChallengeFrame, AuthResponseFrame) async -> Void
    /// One admission decision per authenticated transport, including stateless requests.
    let admit: @Sendable (String) async -> Bool
    /// Register handlers before the first frame can arrive.
    let serve: @Sendable (MCP.Server, Bool) async -> Void
    /// The connection closed, from either end. Called once.
    let closed: @Sendable () async -> Void
}

/// One instance per accepted `NWConnection`, never shared.
actor MCPConnectionManager {
    private let connectionID: UUID
    private let server: MCP.Server
    private let transport: NWConnectionTransport
    private let offersTasks: Bool
    private var tasks: TaskManager?
    private static func makeTasks() -> TaskManager {
        TaskManager(
            configuration: .init(
                defaultTimeToLive: .seconds(360),
                maximumTimeToLive: .seconds(360),
                maximumActiveTasks: 2,
                maximumActiveTasksPerPrincipal: 2,
                sendsStatusNotifications: false
            )
        )
    }
    private let hooks: ConnectionHooks

    init(connectionID: UUID, connection: NWConnection, hooks: ConnectionHooks, supportsTasks: Bool) {
        offersTasks = supportsTasks
        self.connectionID = connectionID
        self.hooks = hooks
        let transport = NWConnectionTransport(
            connection: connection,
            connectionID: connectionID,
            onAuthResponse: hooks.authResponse,
            onClose: hooks.closed
        )
        self.transport = transport
        self.server = MCP.Server(
            name: Bundle.main.name ?? "iMCP",
            version: Bundle.main.shortVersionString ?? "unknown",
            capabilities: MCP.Server.Capabilities(
                tools: .init(listChanged: true)
            ),
            configuration: .init(
                protocolVersions: Version.stateless + Version.handshake,
                cacheHints: [
                    "server/discover": CacheHint(timeToLive: .seconds(60), scope: .private),
                    "tools/list": CacheHint(timeToLive: .seconds(5), scope: .private),
                ],
                maximumSubscriptionStreams: 8,
                maximumSubscriptionStreamsPerPrincipal: 8
            ),
            admissionCheck: { context in
                guard context.isStateless || context.method == "initialize" else { return }
                guard await hooks.admit(context.clientInfo?.name ?? "Unknown client") else {
                    await transport.closeAfterReply(to: context.requestID)
                    throw MCPConnectionDenial.error
                }
            }
        )
    }

    func start() async throws {
        if offersTasks, try await transport.prepareTasks() {
            let manager = Self.makeTasks()
            tasks = manager
            await server.serveTasks(with: manager)
        }
        await hooks.serve(server, tasks != nil)
        try await server.start(transport: transport)
    }

    func notifyToolListChanged() async {
        do {
            Logger.server.debug("Notifying client that tool list changed")
            try await server.notify(ToolListChangedNotification.message())
        } catch {
            Logger.server.error("Failed to notify client of tool list change: \(error)")

            if isClosedSocketError(error) {
                Logger.server.debug("Connection appears to be closed")
                await stop()
            }
        }
    }

    func cancelTasks() async {
        guard let tasks, let records = try? await tasks.store.records(owner: nil) else { return }
        for record in records where !record.status.isTerminal {
            _ = try? await tasks.cancel(id: record.id)
        }
    }

    /// Closes the connection. The transport reports it through `hooks.closed`.
    func stop() async {
        await server.stop()
        await cancelTasks()
        // The server reaches the transport only once it has started; a
        // connection stopped before that still has to be closed.
        await transport.disconnect()
    }
}

/// Distinct from `MCPError.connectionClosed` so a deny is not a dropped session.
enum MCPConnectionDenial {
    static let error = MCPError.invalidRequest(
        "iMCP connection denied. Approve the client in iMCP."
    )
}
