import Foundation
import MCP
import OSLog

struct ToolDefinition: Sendable {
    let kind: ServiceKind
    let serviceID: String
    let serviceName: String
    let localTool: Tool
    let mcpTool: MCP.Tool
}

/// Every tool the services offer, and the rules for listing and calling one.
/// Built once; which services are on is passed in with each request.
struct ToolCatalog: Sendable {
    let definitions: [ToolDefinition]
    private let byName: [String: ToolDefinition]

    init(entries: [ServiceEntry]) throws {
        definitions = try Self.definitions(from: entries)
        var byName: [String: ToolDefinition] = [:]
        for definition in definitions {
            let toolName = definition.localTool.name
            if byName[toolName] != nil {
                throw ToolFailure("Duplicate tool name in registry: \(toolName)")
            } else {
                byName[toolName] = definition
            }
        }
        self.byName = byName
    }

    static func definitions(from entries: [ServiceEntry]) throws -> [ToolDefinition] {
        var definitions: [ToolDefinition] = []
        for entry in entries {
            for tool in entry.service.callableTools(using: entry.activation) {
                definitions.append(
                    ToolDefinition(
                        kind: entry.kind,
                        serviceID: entry.id,
                        serviceName: entry.name,
                        localTool: tool,
                        mcpTool: .init(
                            name: tool.name,
                            description: tool.description,
                            inputSchema: try Value(encoding: tool.inputSchema),
                            annotations: tool.annotations,
                            execution: tool.supportsTasks ? .taskOptional : nil
                        )
                    )
                )
            }
        }
        return definitions
    }

    func contains(_ name: String) -> Bool { byName[name] != nil }

    func tools(enabled enabledServiceIDs: Set<String>, modern: Bool = false, tasks: Bool = false) -> [MCP.Tool] {
        definitions.filter { enabledServiceIDs.contains($0.serviceID) }.map { definition in
            var listed = definition.mcpTool
            if !tasks { listed.execution = nil }
            if modern { listed.outputSchema = definition.localTool.output }
            return listed
        }
    }

    /// Unknown names and known-but-disabled services must not share a string.
    func callable(named name: String, enabled enabledServiceIDs: Set<String>) throws -> ToolDefinition {
        guard let definition = byName[name] else {
            throw ToolFailure("Tool not found: \(name)")
        }
        guard enabledServiceIDs.contains(definition.serviceID) else {
            throw ToolFailure("\(definition.serviceName) is off. Turn it on in the iMCP menu bar.")
        }
        return definition
    }

    static func callResult(for result: ToolResult, structured: Bool = false) -> CallTool.Result {
        switch result {
        case .binary(let mimeType, let data) where mimeType.hasPrefix("audio/"):
            return CallTool.Result(
                content: [.audio(data, mimeType: mimeType)],
                isError: false
            )
        case .binary(let mimeType, let data) where mimeType.hasPrefix("image/"):
            return CallTool.Result(
                content: [.image(data, mimeType: mimeType)],
                isError: false
            )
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
        case .binary:
            return CallTool.Result(
                content: [.text("Unsupported binary result")],
                isError: true
            )
        }
    }

    /// What a failed call sends back. Only `ClientFacingError` text crosses;
    /// the rest stays in the log.
    static func errorResult(for error: Error, toolName: String) -> CallTool.Result {
        let kind =
            error is ToolInputError
            ? "invalid_input"
            : error is ExecutionBudget.Busy ? "busy" : error is CancellationError ? "cancelled" : "execution"
        Logger.server.error("Tool failed: \(kind, privacy: .public)")
        return CallTool.Result(
            content: [.text(sanitizedToolErrorMessage(for: error))],
            isError: true,
            meta: ["imcp.app/error": .string(kind)]
        )
    }

    /// Non-UTF-8 JSON is an error.
    static func jsonText(from data: Data) -> (text: String, isError: Bool) {
        if let text = String(data: data, encoding: .utf8) {
            return (text, false)
        }
        return ("Tool result is not valid UTF-8 JSON", true)
    }
}
