import Foundation
import MCP
import Network
import OSLog

/// The listener and every connection it accepts, from the first byte to the
/// close: authentication, the approval decision, pairing, tool gating, and
/// removal.
actor ServerNetworkManager {
    private struct Connection {
        var session = ConnectionSession()
        var fingerprint: String?
        var access: ClientAccess = .selected([])
        var policyUnavailable = false
        let manager: MCPConnectionManager
        var approval: Task<ApprovalAnswer, Never>?
        var admission: Task<Bool, Never>?
        var setupDeadline: Task<Void, Never>?
    }

    /// Waiting on the approval prompt is the only way a session outlives the
    /// setup deadline without the user or a paired key, so this is the count
    /// that bounds what a peer can pin. Checked there and not when the socket
    /// is accepted: a cap on accepted sockets would let any local process
    /// lock out a paired client by holding that many connections open.
    static let maxSessionsAwaitingApproval = 32

    private let listener: NetworkDiscoveryManager?
    private let pairedClients: PairedClientStore
    private let pairingCodes: PairingCodeIssuer
    private let prompt: ApprovalPrompt
    private let catalog: Result<ToolCatalog, any Error>
    private let clock: WallClock
    private let pairedLookup: Duration

    private var connections: [UUID: Connection] = [:]
    /// What the listener is doing, as last read from it.
    private(set) var listenerState = NetworkDiscoveryManager.State.stopped
    /// Every change of `listenerState`, for the one reader that shows it.
    nonisolated let listenerStates: AsyncStream<NetworkDiscoveryManager.State>
    private let listenerStatesContinuation: AsyncStream<NetworkDiscoveryManager.State>.Continuation
    private var isEnabledState = true
    private(set) var enabledServices: Set<ServiceKind> = []
    private(set) var metrics = ToolMetrics()
    private var budget = ExecutionBudget()

    /// Saves the client's new access, then closes its connections. False when
    /// it could not be saved; the open connections then keep what they had.
    func setAccess(_ access: ClientAccess, for client: PairedClient) async -> Bool {
        await pairedClients.setAccess(access, for: client) { await self.revoke($0) }
    }

    func unpair(fingerprint: String) async {
        await pairedClients.remove(fingerprint: fingerprint) { await self.revoke($0) }
    }

    func unpairAll() async {
        await pairedClients.reset { await self.revoke($0) }
    }

    /// Closes the connections open under `fingerprint`, or under every key for nil.
    private func revoke(_ fingerprint: String?) async {
        let ids = connections.compactMap { id, connection in
            connection.fingerprint != nil && (fingerprint == nil || fingerprint == connection.fingerprint) ? id : nil
        }
        for id in ids { connections[id]?.access = .selected([]) }
        for id in ids { await removeConnection(id) }
    }

    private func authorize(_ definition: ToolDefinition, id: UUID) throws {
        guard isConnectionApproved(id), isEnabledState, enabledServices.contains(definition.kind),
            connections[id]?.access.permits(definition.localTool.name) == true
        else {
            throw ToolFailure("Tool is no longer available.")
        }
    }

    private func execute(_ definition: ToolDefinition, arguments: [String: Value], modern: Bool, id: UUID) async throws
        -> CallTool.Result
    {
        try Task.checkCancellation()
        try authorize(definition, id: id)
        let start = ContinuousClock.now
        var bytes = 0
        var peak = budget.active
        var failure: ToolErrorKind? = .execution
        defer { metrics.record(failure, elapsed: start.duration(to: .now), active: peak, bytes: bytes) }
        do {
            try budget.begin(id, definition.kind)
            peak = budget.active
            defer { budget.end(id, definition.kind) }
            let raw = try await definition.localTool.invoke(arguments) { try await self.authorize(definition, id: id) }
            switch raw {
            case .image(_, let data), .audio(_, let data), .json(let data): bytes = data.count
            }
            let result = ToolCatalog.callResult(for: raw, structured: modern && definition.localTool.output != nil)
            if result.isError != true { failure = nil }
            return result
        } catch {
            failure = ToolErrorKind(error)
            throw error
        }
    }

    /// `listener` nil keeps the manager from ever listening; connections can
    /// still be handed to `accept`. A `catalog` that could not be built does
    /// not stop the app: each tools request is answered with its error.
    init(
        listener: NetworkDiscoveryManager?,
        pairedClients: PairedClientStore,
        pairingCodes: PairingCodeIssuer,
        catalog: Result<ToolCatalog, any Error>,
        clock: WallClock,
        pairedLookup: Duration = HandshakeDeadline.pairedLookup,
        prompt: @escaping ApprovalPrompt
    ) {
        self.listener = listener
        self.pairedClients = pairedClients
        self.pairingCodes = pairingCodes
        self.catalog = catalog
        self.clock = clock
        self.pairedLookup = pairedLookup
        self.prompt = prompt
        (listenerStates, listenerStatesContinuation) = AsyncStream.makeStream()
    }

    // MARK: - Listener

    func setEnabled(_ enabled: Bool) async {
        isEnabledState = enabled
        Logger.server.info("iMCP enabled state changed to: \(enabled)")
        if enabled {
            await start()
        } else {
            await stop()
        }
    }

    private func start() async {
        guard let listener else {
            Logger.server.notice("Not listening: this host has no network listener")
            return
        }
        Logger.server.info("Starting network manager")
        await listener.start(
            onChange: { [weak self] in
                Task { await self?.listenerChanged() }
            },
            onConnection: { [weak self] connection in
                Task { await self?.accept(connection) }
            }
        )
    }

    private func stop() async {
        if let listener {
            Logger.server.info("Stopping network manager")
            await listener.stop()
            await listenerChanged()
        }
        for id in Array(connections.keys) {
            await removeConnection(id)
        }
    }

    /// Reads the listener's state now, so a change reported late or out of
    /// order still lands on the current one.
    private func listenerChanged() async {
        guard let state = await listener?.state, state != listenerState else { return }
        listenerState = state
        switch state {
        case .listening(let port):
            // Publish the port for the CLI's loopback fast path. Bonjour
            // resolution hangs when the client lacks Local Network permission.
            publishListenerEndpoint(port: port)
        case .stopped:
            ListenerEndpointFile.remove()
        case .starting, .failed:
            // The file keeps the old port until a listener is ready again. A
            // stale port only bumps the CLI to its Bonjour fallback.
            break
        }
        listenerStatesContinuation.yield(state)
    }

    // MARK: - Enabled services

    private var enabledTaskServices: Set<ServiceKind> {
        ((try? catalog.get().taskServices) ?? []).intersection(enabledServices)
    }

    func updateEnabledServices(_ services: Set<ServiceKind>) async {
        guard enabledServices != services else { return }
        let cancel = !enabledTaskServices.isSubset(of: services)
        visibleTools.removeAll(keepingCapacity: true)
        enabledServices = services

        if case .listening(let port) = listenerState {
            publishListenerEndpoint(port: port)
        }

        notifyApprovedToolListChanged()
        if cancel {
            for entry in connections.values { await entry.manager.cancelTasks() }
        }
    }

    private func publishListenerEndpoint(port: UInt16) {
        do {
            try ListenerEndpointFile.write(port: port, enabledServices: enabledServices.map(\.rawValue).sorted())
            Logger.server.info("Wrote listener endpoint file (port \(port))")
        } catch {
            Logger.server.error("Failed to write listener endpoint file: \(error)")
        }
    }

    /// Only approved connections get told; the rest see no tools anyway.
    private func notifyApprovedToolListChanged() {
        let managers = connections.values.filter(\.session.isApproved).map(\.manager)
        Task {
            for manager in managers {
                await manager.notifyToolListChanged()
            }
        }
    }

    // MARK: - Connections

    func accept(_ connection: NWConnection) {
        let id = UUID()
        Logger.server.info("Handling new connection: \(id)")

        // The SDK walks tools/list on every call when a task manager is
        // installed. Negotiate once, only if a task-capable service is on.
        let manager = MCPConnectionManager(
            connectionID: id,
            connection: connection,
            hooks: hooks(for: id),
            supportsTasks: !enabledTaskServices.isEmpty
        )
        var entry = Connection(manager: manager)
        let clock = clock
        let deadline = clock.date(after: HandshakeDeadline.setup)
        entry.setupDeadline = Task { [weak self] in
            guard (try? await clock.sleepUntil(deadline)) != nil else { return }
            await self?.closeIfStalled(id)
        }
        connections[id] = entry

        Task { [weak self] in
            do {
                try await manager.start()
                Logger.server.notice("Connection \(id) successfully established")
            } catch {
                Logger.server.error("Failed to establish connection \(id): \(error)")
                await self?.removeConnection(id)
            }
        }
    }

    private func hooks(for id: UUID) -> ConnectionHooks {
        ConnectionHooks(
            authResponse: { [weak self] challenge, response in
                await self?.processAuthResponse(connectionID: id, challenge: challenge, response: response)
            },
            admit: { [weak self] clientInfo in
                await self?.admit(id, clientInfo: clientInfo) ?? false
            },
            serve: { [weak self] server, supportsTasks in
                await self?.registerHandlers(for: server, connectionID: id, supportsTasks: supportsTasks)
            },
            closed: { [weak self] in
                await self?.removeConnection(id)
            }
        )
    }

    func isConnectionApproved(_ id: UUID) -> Bool {
        connections[id]?.session.isApproved ?? false
    }

    func removeConnection(_ id: UUID) async {
        guard var entry = connections[id] else {
            Logger.server.debug("Connection \(id) already removed, skipping")
            return
        }
        guard entry.session.phase != .removing else {
            Logger.server.debug("Connection \(id) removal already in progress, skipping")
            return
        }

        entry.session.phase = .removing
        connections[id] = entry
        Logger.server.debug("Removing connection: \(id)")

        entry.setupDeadline?.cancel()
        // Withdraws a request still on the approval prompt.
        entry.admission?.cancel()
        entry.approval?.cancel()
        await entry.manager.stop()
        connections.removeValue(forKey: id)
    }

    /// Runs in the setup deadline's task, so a cancel that lands after its
    /// sleep ended but before it reached the actor still stops it.
    private func closeIfStalled(_ id: UUID) async {
        guard !Task.isCancelled, let session = connections[id]?.session, session.isStalledSetup else { return }
        Logger.server.warning("Connection \(id) setup timed out, closing it")
        await removeConnection(id)
    }

    private enum ToolAccess {
        case unapproved
        case disabled
        case enabled(ToolCatalog, Set<ServiceKind>, ClientAccess)
    }

    /// Check approval and charge a rejected request in the same actor turn.
    private func toolAccess(for id: UUID) async throws -> ToolAccess {
        if isConnectionApproved(id) {
            // Reachable between switching iMCP off and the session's removal.
            guard isEnabledState else { return .disabled }
            return .enabled(try catalog.get(), enabledServices, connections[id]?.access ?? .selected([]))
        }
        guard var entry = connections[id] else { return .unapproved }
        let limitReached = entry.session.recordUnapprovedRequest()
        connections[id] = entry
        guard limitReached else { return .unapproved }
        Logger.server.error(
            "Closing unapproved connection \(id, privacy: .public) after \(entry.session.unapprovedRequests) rejected requests"
        )
        await removeConnection(id)
        return .unapproved
    }

    // MARK: - Authentication and admission

    func processAuthResponse(
        connectionID: UUID,
        challenge: AuthChallengeFrame,
        response: AuthResponseFrame
    ) async {
        guard challenge.connectionID == connectionID else {
            Logger.server.warning("Auth response connection ID mismatch for \(connectionID)")
            return
        }

        guard let currentAuth = connections[connectionID]?.session.auth else { return }

        // One-shot: a second AUTH-RESPONSE must not upgrade trust mid-approval.
        guard case .none = currentAuth else {
            Logger.server.debug("Ignoring duplicate auth response for \(connectionID)")
            return
        }

        guard
            let fingerprint = AuthResponseFrame.verifiedFingerprint(
                response: response,
                challenge: challenge
            )
        else {
            connections[connectionID]?.session.auth = .invalidSignature
            Logger.server.notice(
                "\(AuthPreambleDiagnostics.invalidSignature) connection=\(connectionID)"
            )
            return
        }

        connections[connectionID]?.fingerprint = fingerprint
        guard let paired = await pairedClients.pairedList(within: pairedLookup) else {
            connections[connectionID]?.policyUnavailable = true
            connections[connectionID]?.access = .selected([])
            connections[connectionID]?.session.auth = .verifiedUnpaired(fingerprint: fingerprint)
            return
        }
        if let client = paired.first(where: { $0.fingerprint == fingerprint }) {
            connections[connectionID]?.access = client.access
            connections[connectionID]?.session.auth = .preAuthenticated(fingerprint: fingerprint, byCode: false)
            Logger.server.notice(
                "\(AuthPreambleDiagnostics.verifiedPaired) connection=\(connectionID)"
            )
            return
        }

        if let submittedCode = response.pairingCode, let access = await pairingCodes.redeem(submittedCode) {
            connections[connectionID]?.access = access
            // The session may have been removed during the await; this then writes nothing.
            connections[connectionID]?.session.auth = .preAuthenticated(fingerprint: fingerprint, byCode: true)
            Logger.server.notice(
                "\(AuthPreambleDiagnostics.verifiedPaired) connection=\(connectionID) via-pairing-code"
            )
            return
        }

        if response.pairingCode != nil {
            Logger.server.warning("Invalid or expired pairing code for connection \(connectionID)")
        }

        connections[connectionID]?.session.auth = .verifiedUnpaired(fingerprint: fingerprint)
        Logger.server.notice(
            "\(AuthPreambleDiagnostics.verifiedUnpaired) connection=\(connectionID)"
        )
    }

    private var hasRoomToAwaitApproval: Bool {
        connections.values.count(where: { $0.session.phase == .awaitingApproval })
            < Self.maxSessionsAwaitingApproval
    }

    /// Stateless requests can race on the same socket. Only the first can
    /// prompt or persist a pairing. Request metadata never establishes trust.
    private func admit(_ id: UUID, clientInfo: String) async -> Bool {
        guard let entry = connections[id], entry.session.phase != .removing else { return false }
        if entry.session.isApproved { return true }
        if let pending = entry.admission { return await pending.value && isConnectionApproved(id) }
        let decision = Task { await self.decideAdmission(id, clientInfo: clientInfo) }
        connections[id]?.admission = decision
        return await decision.value && isConnectionApproved(id)
    }

    private func decideAdmission(_ id: UUID, clientInfo: String) async -> Bool {
        guard let session = connections[id]?.session else { return false }
        let clientName = Self.sanitizedClientName(clientInfo)

        if case .none = session.auth {
            Logger.server.notice("\(AuthPreambleDiagnostics.noResponseGrace) connection=\(id)")
        }

        let pairing: (fingerprint: String, route: PairingOutcome.Route)?
        switch session.admission(hasRoomToAwaitApproval: hasRoomToAwaitApproval) {
        case .admit(let pairingFingerprint):
            Logger.server.info("Auto-approving pre-authenticated connection \(id)")
            pairing = pairingFingerprint.map { ($0, .pairingCode) }
        case .deny(.invalidSignature):
            Logger.server.notice("Denying connection \(id): auth response did not verify")
            return false
        case .deny(.approvalQueueFull):
            Logger.server.warning("Denying connection \(id): approval queue is full")
            return false
        case .ask(let verifiedFingerprint):
            let request = ConnectionApprovalRequest(
                connectionID: id,
                clientName: clientName,
                verifiedFingerprint: verifiedFingerprint,
                policyUnavailable: connections[id]?.policyUnavailable == true,
                choices: (try? catalog.get().choices(enabled: enabledServices)) ?? []
            )
            let answer = await askForApproval(request)
            guard case .approved(let pair, let access) = answer else { return false }
            if !request.policyUnavailable { connections[id]?.access = access }
            // The person's decision stands even if the connection closed
            // while it was on its way. Only a key the preamble verified is paired.
            pairing = pair && !request.policyUnavailable ? request.verifiedFingerprint.map { ($0, .approval) } : nil
        }

        if let pairing {
            // The save is bounded by its own deadline. Left to the setup
            // deadline it could close the session after its key was saved.
            connections[id]?.setupDeadline?.cancel()
            await pairedClients.pair(
                PairedClient(
                    fingerprint: pairing.fingerprint,
                    label: clientName,
                    addedAt: Date(),
                    policy: .init(revision: UUID(), access: connections[id]?.access ?? .selected([]))
                ),
                route: pairing.route
            )
        }

        // Closed while the prompt was up, or while pairing: approving a
        // removed connection must not leak it into the approved set.
        guard var entry = connections[id], entry.session.phase != .removing else {
            Logger.server.debug("Ignoring approval for removed connection: \(id)")
            return false
        }
        entry.session.phase = .approved
        entry.setupDeadline?.cancel()
        connections[id] = entry
        return true
    }

    /// The name a client reports about itself. Untrusted: it is shown in the
    /// approval dialog and stored as the paired client's label, so it is
    /// reduced to one bounded line with no control or formatting characters.
    /// Scalars are bounded too, because one character can carry any number of
    /// combining marks.
    static func sanitizedClientName(_ name: String) -> String {
        let scalars = name.unicodeScalars.lazy.filter {
            !CharacterSet.controlCharacters.contains($0) && !CharacterSet.newlines.contains($0)
        }.prefix(256)
        let cleaned = String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? "Unknown client" : String(cleaned.prefix(64))
    }

    private func askForApproval(_ request: ConnectionApprovalRequest) async -> ApprovalAnswer {
        let id = request.connectionID
        guard var entry = connections[id] else { return .denied }
        let prompt = self.prompt
        let approval = Task { await prompt(request) }
        entry.approval = approval
        entry.session.phase = .awaitingApproval
        connections[id] = entry

        let answer = await approval.value
        if var entry = connections[id], entry.session.phase == .awaitingApproval {
            entry.approval = nil
            entry.session.phase = .settingUp
            connections[id] = entry
        }
        return answer
    }

    // MARK: - Requests

    private struct Listing: Hashable {
        let modern: Bool
        let tasks: Bool
    }
    private var visibleTools: [Listing: [MCP.Tool]] = [:]

    private func list(_ catalog: ToolCatalog, for key: Listing) -> [MCP.Tool] {
        if let tools = visibleTools[key] { return tools }
        let tools = catalog.tools(enabled: enabledServices, modern: key.modern, tasks: key.tasks)
        visibleTools[key] = tools
        return tools
    }

    private func registerHandlers(for server: MCP.Server, connectionID: UUID, supportsTasks: Bool) async {
        await server.setHandler(for: ListPrompts.self) { _, _ in
            Logger.server.debug("Handling ListPrompts request for \(connectionID)")
            return ListPrompts.Result(prompts: [])
        }

        await server.setHandler(for: ListResources.self) { _, _ in
            Logger.server.debug("Handling ListResources request for \(connectionID)")
            return ListResources.Result(resources: [])
        }

        await server.setHandler(for: ListTools.self) { [weak self] _, context in
            guard let self else {
                return ListTools.Result(tools: [])
            }

            Logger.server.debug("Handling ListTools request for \(connectionID)")

            let tools: [MCP.Tool]
            switch try await self.toolAccess(for: connectionID) {
            case .unapproved:
                Logger.server.warning(
                    "ListTools rejected for unapproved connection: \(connectionID, privacy: .public)"
                )
                throw MCPError.internalError(
                    "iMCP connection is not approved. Approve the client in iMCP; if it is already paired, reconnect."
                )
            case .disabled:
                tools = []
            case .enabled(let catalog, _, let access):
                let enabled = await self.list(catalog, for: Listing(modern: context.isStateless, tasks: supportsTasks))
                tools = access == .all ? enabled : enabled.filter { access.permits($0.name) }
            }

            Logger.server.debug("Returning \(tools.count) available tools for \(connectionID)")
            return ListTools.Result(tools: tools)
        }

        await server.setHandler(for: CallTool.self) { [weak self] params, context in
            guard let self else {
                return CallTool.Result(
                    content: [.text("Server unavailable")],
                    isError: true
                )
            }

            Logger.server.debug("Tool call received from \(connectionID): \(params.name)")

            do {
                switch try await self.toolAccess(for: connectionID) {
                case .unapproved:
                    Logger.server.warning(
                        "Tool call rejected for unapproved connection: \(connectionID, privacy: .public)"
                    )
                    return CallTool.Result(
                        content: [
                            .text(
                                "Connection is not approved. Please approve the client in iMCP."
                            )
                        ],
                        isError: true
                    )
                case .disabled:
                    Logger.server.notice("Tool call rejected: iMCP is disabled")
                    return CallTool.Result(
                        content: [
                            .text(
                                "iMCP is currently disabled. Please enable it to use tools."
                            )
                        ],
                        isError: true
                    )
                case .enabled(let catalog, let services, let access):
                    guard access.permits(params.name),
                        let definition = try catalog.callable(named: params.name, enabled: services)
                    else {
                        throw MCPError.invalidParams("Unknown tool")
                    }
                    if params.task != nil && (!supportsTasks || !definition.localTool.supportsTasks) {
                        throw MCPError.invalidParams("Tasks were not negotiated for this tool")
                    }
                    if definition.localTool.supportsTasks {
                        let modern = context.isStateless
                        return try await context.runAsTask { task in
                            try? await task.reportProgress(0, total: 1, message: "Starting")
                            do {
                                let result = try await self.execute(
                                    definition,
                                    arguments: params.arguments ?? [:],
                                    modern: modern,
                                    id: connectionID
                                )
                                try? await task.reportProgress(1, total: 1, message: "Finished")
                                return result
                            } catch {
                                return ToolCatalog.errorResult(for: error)
                            }
                        }
                    }
                    let result = try await self.execute(
                        definition,
                        arguments: params.arguments ?? [:],
                        modern: context.isStateless,
                        id: connectionID
                    )
                    Logger.server.debug("Tool \(params.name) executed successfully for \(connectionID)")
                    return result
                }
            } catch let error as MCPError { throw error } catch {
                return ToolCatalog.errorResult(for: error)
            }
        }
    }
}
