import XCTest
import OpenAIResponses
import OpenAIMock
@testable import CentipedeAsk

/// Shared setup for the ChatGPTProvider suites: a mock server and a signed-in
/// `ChatGPTAuth` whose access token is fresh, so no refresh request is made.
class ProviderTestCase: XCTestCase {
    var server: OpenAIMockServer!
    var dir: URL!
    var provider: ChatGPTProvider!
    let token = "at_test_token"

    override func setUp() async throws {
        server = try await OpenAIMockServer.start()
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("provider-\(UUID().uuidString)")
        let store = ChatGPTCredentialStore(configDir: dir)
        try store.withLock {
            var c = try store.load()
            c.accounts["user-1"] = ChatGPTAccount(
                subject: "user-1", issuer: "https://auth.openai.com", clientId: "oaiapp_test", email: "a@b.c",
                idToken: "x.y.z",
                tokens: ChatGPTTokens(
                    accessToken: token, refreshToken: "rt", tokenType: "Bearer",
                    expiresAt: Date().addingTimeInterval(3600), earliestRefreshAt: nil,
                    scopes: AuthorizationRequest.scopes.split(separator: " ").map(String.init),
                    savedAt: Date()))
            c.selectedSubject = "user-1"
            try store.save(c)
        }
        let endpoints = ChatGPTEndpoints.local(server.baseURL)
        let auth = ChatGPTAuth(store: store, endpoints: endpoints, http: URLSessionHTTP())
        provider = ChatGPTProvider(auth: auth, endpoints: endpoints)
    }

    override func tearDown() async throws {
        await server.stop()
        try? FileManager.default.removeItem(at: dir)
    }

    static let completedEmpty = #"{"type":"response.completed","response":{"output":[]}}"#

    func request(input: [InputItem] = [.userText("hi")], effort: String? = nil,
                 encrypted: Bool = false, parallel: Bool? = nil) -> TurnRequest {
        TurnRequest(
            model: "gpt-test", instructions: "be brief", input: input, namespace: "centipede",
            namespaceDescription: "Roon controls",
            tools: [ToolSpec(name: "now_playing", description: "What is playing",
                             parameters: .object(["type": .string("object")]))],
            reasoningEffort: effort, includeEncryptedReasoning: encrypted, parallelToolCalls: parallel)
    }
}
