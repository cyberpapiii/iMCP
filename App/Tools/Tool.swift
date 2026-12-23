import Foundation
import OrderedCollections
import JSONSchema
import MCP
import Ontology

enum ToolResult: Sendable {
    case json(Data)
    case image(ImageFormat, Data)
    case audio(mimeType: String, Data)
}

struct Tool: Sendable {
    let name: String
    let description: String
    let inputSchema: JSONSchema
    let annotations: MCP.Tool.Annotations
    private let implementation: @Sendable ([String: Value]) async throws -> ToolResult

    /// A tool whose input schema is its `arguments`, in order, accepting no
    /// other key.
    init(
        name: String,
        description: String,
        arguments: [any ToolArgumentDeclaration],
        annotations: MCP.Tool.Annotations,
        implementation: @Sendable @escaping ([String: Value]) async throws -> ToolResult
    ) {
        self.init(
            name: name,
            description: description,
            arguments: arguments,
            annotations: annotations,
            result: implementation
        )
    }

    init(
        name: String,
        description: String,
        arguments: [any ToolArgumentDeclaration],
        annotations: MCP.Tool.Annotations,
        implementation: @Sendable @escaping ([String: Value]) async throws -> Value
    ) {
        self.init(
            name: name,
            description: description,
            arguments: arguments,
            annotations: annotations,
            result: { input in try Self.encodeJSON(try await implementation(input)) }
        )
    }

    init<T: Encodable>(
        name: String,
        description: String,
        arguments: [any ToolArgumentDeclaration],
        annotations: MCP.Tool.Annotations,
        implementation: @Sendable @escaping ([String: Value]) async throws -> T
    ) {
        self.init(
            name: name,
            description: description,
            arguments: arguments,
            annotations: annotations,
            result: { input in try Self.encodeJSON(try await implementation(input)) }
        )
    }

    /// An object of `arguments`, accepting no other key: a tool's input, or
    /// an object nested in it.
    static func inputSchema(_ arguments: [any ToolArgumentDeclaration], description: String? = nil) -> JSONSchema {
        .object(
            description: description,
            properties: OrderedDictionary(uniqueKeysWithValues: arguments.flatMap(\.properties)),
            required: arguments.flatMap(\.requiredKeys),
            additionalProperties: false
        )
    }

    private init(
        name: String,
        description: String,
        arguments: [any ToolArgumentDeclaration],
        annotations: MCP.Tool.Annotations,
        result implementation: @Sendable @escaping ([String: Value]) async throws -> ToolResult
    ) {
        self.name = name
        self.description = description
        self.inputSchema = Self.inputSchema(arguments)
        self.arguments = arguments
        accepted = Set(arguments.flatMap { $0.properties.map(\.key) + $0.aliases })
        self.annotations = annotations
        self.implementation = implementation
    }

    private(set) var supportsTasks = false
    func taskOptional() -> Tool {
        var copy = self
        copy.supportsTasks = true
        return copy
    }

    private(set) var output: Value?
    func reporting(_ schema: Value) -> Tool {
        var copy = self
        copy.output = schema
        return copy
    }

    private let accepted: Set<String>
    private let arguments: [any ToolArgumentDeclaration]
    private var activation: (@Sendable () async throws -> Void)?

    func preceded(by step: @Sendable @escaping () async throws -> Void) -> Tool {
        var copy = self
        copy.activation = step
        return copy
    }

    func callAsFunction(_ input: [String: Value]) async throws -> ToolResult {
        try await invoke(input, recheck: {})
    }

    func invoke(_ input: [String: Value], recheck: @Sendable () async throws -> Void) async throws -> ToolResult {
        if let extra = input.keys.first(where: { !accepted.contains($0) }) {
            throw ToolInputError("Unknown argument: \(extra.prefix(80))")
        }
        if let activation {
            for argument in arguments { try argument.validate(input) }
            try await activation()
            try await recheck()
        }
        try Task.checkCancellation()
        return try await implementation(input)
    }

    private static func encodeJSON<T: Encodable>(_ value: T) throws -> ToolResult {
        let encoder = JSONEncoder()
        encoder.userInfo[Ontology.DateTime.timeZoneOverrideKey] = TimeZone.current
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return .json(try encoder.encode(value))
    }
}
