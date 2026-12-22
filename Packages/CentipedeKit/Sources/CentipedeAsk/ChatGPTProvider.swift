import Foundation
import CentipedeCore
import OpenAIResponses

public struct ChatGPTModel: Sendable, Equatable {
    public var slug: String
    public var displayName: String
    public init(slug: String, displayName: String) { self.slug = slug; self.displayName = displayName }
}

public struct ToolSpec: Sendable {
    public var name: String
    public var description: String
    public var parameters: JSONValue
    /// Strict schema adherence. The catalog's tools have optional properties,
    /// which strict mode rejects, so the ask sends them with `false`.
    public var strict: Bool
    public init(name: String, description: String, parameters: JSONValue, strict: Bool = true) {
        self.name = name; self.description = description; self.parameters = parameters
        self.strict = strict
    }
}

public struct TurnRequest: Sendable {
    public var model: String
    public var instructions: String
    public var input: [InputItem]
    public var namespace: String
    public var namespaceDescription: String
    public var tools: [ToolSpec]
    public var reasoningEffort: String?
    public var includeEncryptedReasoning: Bool
    public var parallelToolCalls: Bool?
    public var toolChoice: JSONValue?

    public init(model: String, instructions: String, input: [InputItem], namespace: String,
                namespaceDescription: String, tools: [ToolSpec], reasoningEffort: String? = nil,
                includeEncryptedReasoning: Bool = false, parallelToolCalls: Bool? = nil,
                toolChoice: JSONValue? = nil) {
        self.model = model; self.instructions = instructions; self.input = input
        self.namespace = namespace; self.namespaceDescription = namespaceDescription
        self.tools = tools; self.reasoningEffort = reasoningEffort
        self.includeEncryptedReasoning = includeEncryptedReasoning
        self.parallelToolCalls = parallelToolCalls
        self.toolChoice = toolChoice
    }
}

public struct FunctionCall: Sendable, Equatable {
    public var callId: String
    public var namespace: String?
    public var name: String
    public var arguments: String
    public init(callId: String, namespace: String?, name: String, arguments: String) {
        self.callId = callId; self.namespace = namespace; self.name = name; self.arguments = arguments
    }
}

public struct TurnResult: Sendable {
    public var text: String
    public var calls: [FunctionCall]
    /// `reasoning` output items verbatim, to resend as `InputItem.raw`.
    public var reasoning: [JSONValue]
    public var requestId: String?
}

/// Lists models and runs one streamed Responses turn on the user's ChatGPT
/// plan. Never retries; reads no environment variables.
public struct ChatGPTProvider: Sendable {
    let auth: ChatGPTAuth
    let endpoints: ChatGPTEndpoints
    private let session: URLSession
    private let streamTap: (@Sendable (String) -> Void)?
    private static let errorBodyLimit = 64 * 1024

    public init(auth: ChatGPTAuth, endpoints: ChatGPTEndpoints,
                session: URLSession = URLSessionHTTP.makeSession(timeout: 180)) {
        self.auth = auth; self.endpoints = endpoints; self.session = session
        self.streamTap = nil
    }

    /// Developer tooling (the smoke tool) only. `streamTap` receives each
    /// stream's raw SSE text once it ends; it fires for streams that end in
    /// an error too.
    package init(auth: ChatGPTAuth, endpoints: ChatGPTEndpoints,
                 session: URLSession = URLSessionHTTP.makeSession(timeout: 180),
                 streamTap: @escaping @Sendable (String) -> Void) {
        self.auth = auth; self.endpoints = endpoints; self.session = session
        self.streamTap = streamTap
    }

    public func listModels() async throws -> [ChatGPTModel] {
        var request = URLRequest(url: endpoints.apiBase.appendingPathComponent("models"))
        request.httpMethod = "GET"
        request.setValue("Bearer \(try await auth.accessToken())", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, http) = try await perform { try await session.data(for: request) }
        let requestId = http.value(forHTTPHeaderField: "x-request-id")
        guard (200..<300).contains(http.statusCode) else {
            throw OpenAIErrorMapping.map(status: http.statusCode, body: data, requestId: requestId)
        }
        guard let json = try? JSONDecoder().decode(JSONValue.self, from: data),
              case .array(let entries)? = json["models"] else { throw ChatGPTError.invalidResponse }
        return entries.compactMap { e in
            guard let slug = e["slug"]?.stringValue, e["visibility"]?.stringValue == "list" else { return nil }
            return ChatGPTModel(slug: slug, displayName: e["display_name"]?.stringValue ?? slug)
        }
    }

    /// The wire form of one tool spec.
    static func functionTool(_ spec: ToolSpec) -> FunctionTool {
        FunctionTool(name: spec.name, description: spec.description, parameters: spec.parameters, strict: spec.strict)
    }

    public func turn(_ request: TurnRequest) async throws -> TurnResult {
        let body = ResponsesRequest(
            model: request.model, instructions: request.instructions, input: request.input,
            tools: [.namespace(name: request.namespace, description: request.namespaceDescription,
                               tools: request.tools.map(Self.functionTool))],
            reasoning: request.reasoningEffort.map(Reasoning.init(effort:)),
            include: request.includeEncryptedReasoning ? ["reasoning.encrypted_content"] : nil,
            parallelToolCalls: request.parallelToolCalls, toolChoice: request.toolChoice)
        var urlRequest = URLRequest(url: endpoints.apiBase.appendingPathComponent("responses"))
        urlRequest.httpMethod = "POST"
        urlRequest.httpBody = try JSONEncoder().encode(body)
        urlRequest.setValue("Bearer \(try await auth.accessToken())", forHTTPHeaderField: "Authorization")
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.setValue("text/event-stream", forHTTPHeaderField: "Accept")

        let (bytes, http) = try await perform { try await session.bytes(for: urlRequest) }
        let requestId = http.value(forHTTPHeaderField: "x-request-id")
        guard (200..<300).contains(http.statusCode) else {
            var data = Data()
            do {
                for try await b in bytes {
                    if data.count < Self.errorBodyLimit { data.append(b) }
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as URLError where error.code == .cancelled {
                throw CancellationError()
            } catch {}
            try Task.checkCancellation()
            throw OpenAIErrorMapping.map(status: http.statusCode, body: data, requestId: requestId)
        }

        var parser = SSEParser()
        var events = ResponseEvents()
        var raw = Data()
        defer { if let streamTap { streamTap(String(decoding: raw, as: UTF8.self)) } }
        func handle(_ payload: String?) throws {
            guard let payload, !payload.isEmpty else { return }
            guard let value = try? JSONDecoder().decode(JSONValue.self, from: Data(payload.utf8)) else {
                throw ChatGPTError.invalidStream
            }
            try events.apply(value)
        }
        do {
            scan: for try await byte in bytes {
                if streamTap != nil { raw.append(byte) }
                try handle(parser.feed(byte: byte))
                if events.completed { break scan }
            }
            if !events.completed { try handle(parser.finish()) }
        } catch let error as ChatGPTError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError {
            if error.code == .cancelled { throw CancellationError() }
            throw ChatGPTError.streamInterrupted
        } catch {
            throw ChatGPTError.streamInterrupted
        }
        try Task.checkCancellation()
        guard events.completed else { throw ChatGPTError.streamInterrupted }
        return TurnResult(text: events.text, calls: events.calls, reasoning: events.reasoning, requestId: requestId)
    }

    /// Runs a request, mapping cancellation and transport failures before any
    /// response arrived.
    private func perform<T: Sendable>(_ work: () async throws -> (T, URLResponse)) async throws -> (T, HTTPURLResponse) {
        do {
            let (value, response) = try await work()
            guard let http = response as? HTTPURLResponse else { throw ChatGPTError.network }
            return (value, http)
        } catch let error as URLError {
            if error.code == .cancelled { throw CancellationError() }
            throw ChatGPTError.network
        }
    }
}
