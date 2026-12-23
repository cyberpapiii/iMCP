import Foundation
import MCP
import OSLog

struct ToolDefinition: Sendable {
    let kind: ServiceKind
    let localTool: Tool
    let mcpTool: MCP.Tool
}

/// Every tool the services offer, and the rules for listing and calling one.
/// Built once; which services are on is passed in with each request.
struct ToolCatalog: Sendable {
    let definitions: [ToolDefinition]
    /// The services with a tool that can run as a task.
    let taskServices: Set<ServiceKind>
    private let byName: [String: ToolDefinition]

    init(entries: [ServiceEntry]) throws {
        definitions = try entries.flatMap { entry in
            try entry.service.callableTools(using: entry.activation).map { tool in
                ToolDefinition(
                    kind: entry.kind,
                    localTool: tool,
                    mcpTool: .init(
                        name: tool.name,
                        description: tool.description,
                        inputSchema: try Value(encoding: tool.inputSchema),
                        annotations: tool.annotations,
                        execution: tool.supportsTasks ? .taskOptional : nil
                    )
                )
            }
        }
        taskServices = Set(definitions.filter(\.localTool.supportsTasks).map(\.kind))
        byName = try Dictionary(definitions.map { ($0.localTool.name, $0) }) { first, _ in
            throw ToolFailure("Duplicate tool name in registry: \(first.localTool.name)")
        }
    }

    /// What the access picker offers: every tool, whether or not its service is on.
    func choices(enabled: Set<ServiceKind>) -> [ToolChoice] {
        definitions.map { ToolChoice($0, enabled: enabled.contains($0.kind)) }
    }

    func tools(enabled: Set<ServiceKind>, modern: Bool = false, tasks: Bool = false) -> [MCP.Tool] {
        definitions.filter { enabled.contains($0.kind) }.map { definition in
            var listed = definition.mcpTool
            if !tasks { listed.execution = nil }
            if modern { listed.outputSchema = definition.localTool.output }
            return listed
        }
    }

    /// Nil for an unknown name; throws for a tool whose service is off, so the
    /// caller can tell the two apart.
    func callable(named name: String, enabled: Set<ServiceKind>) throws -> ToolDefinition? {
        guard let definition = byName[name] else { return nil }
        guard enabled.contains(definition.kind) else {
            throw ToolFailure("\(definition.kind.rawValue) is off. Turn it on in the iMCP menu bar.")
        }
        return definition
    }

    static func callResult(for result: ToolResult, structured: Bool = false) -> CallTool.Result {
        switch result {
        case .audio(let mimeType, let data):
            return CallTool.Result(content: [.audio(data, mimeType: mimeType)], isError: false)
        case .image(let format, let data):
            return CallTool.Result(content: [.image(data, mimeType: format.mimeType)], isError: false)
        case .json(let data):
            if structured {
                guard let value = try? JSONDecoder().decode(Value.self, from: data), case .object = value else {
                    return CallTool.Result(content: [.text("Invalid structured result")], isError: true)
                }
                // A gateway can negotiate a newer revision than its downstream client.
                return CallTool.Result(
                    content: [.text(String(decoding: data, as: UTF8.self))],
                    structuredContent: value
                )
            }
            let encoded = jsonText(from: data)
            return CallTool.Result(
                content: [.text(encoded.text)],
                isError: encoded.isError
            )
        }
    }

    /// What a failed call sends back: `ClientFacingError` text or the generic
    /// message, and the error's kind. The log gets the kind alone.
    static func errorResult(for error: Error) -> CallTool.Result {
        let kind = ToolErrorKind(error).rawValue
        Logger.server.error("Tool failed: \(kind, privacy: .public)")
        return CallTool.Result(
            content: [.text(sanitizedToolErrorMessage(for: error))],
            isError: true,
            meta: ["imcp.app/error": .string(kind)]
        )
    }

    static func jsonText(from data: Data) -> (text: String, isError: Bool) {
        if let text = String(data: data, encoding: .utf8) {
            return (text, false)
        }
        return ("Tool result is not valid UTF-8 JSON", true)
    }
}
