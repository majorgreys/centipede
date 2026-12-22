import Foundation
import CentipedeAsk
import CentipedeCore
import OpenAIResponses

// Developer-only live probe of the ChatGPT plan route. Sign in from
// Centipede's Settings first. Prints request ids and error codes only, never
// tokens, email or reply text. `make ask-smoke ARGS="--record DIR"`.
//
// --record files are redacted, but they still contain the model's text (the
// probes' benign replies) and are checked only by pattern: read every file
// before committing it.

setvbuf(stdout, nil, _IOLBF, 0)

func usage() {
    print("""
    usage: centipede-ask-smoke [--model SLUG] [--record DIR] [--config-dir DIR]

    Probes models, text, tool calls and the effort / include / parallel options
    against the live ChatGPT route. One request per probe; stops at the first
    plan limit. --record DIR writes each probe's redacted SSE to DIR/<probe>.sse.
    Recordings still contain the model's text (the probes' benign replies): read
    them before committing. A recording that still looks like it holds a token,
    a bearer header or an email is refused and fails the run.
    Exit 1 if any probe failed for a reason other than a rejected option.
    Don't suspend it (Ctrl-Z) mid-run: a token refresh holds the credentials
    lock (chatgpt.json.lock) until it finishes, and Centipede waits on it.
    """)
}

var model: String?
var recordDir: URL?
var configDir = CentipedePaths.configDir
var args = Array(CommandLine.arguments.dropFirst())
while !args.isEmpty {
    let a = args.removeFirst()
    switch a {
    case "-h", "--help": usage(); exit(0)
    case "--model" where !args.isEmpty: model = args.removeFirst()
    case "--record" where !args.isEmpty: recordDir = URL(fileURLWithPath: args.removeFirst(), isDirectory: true)
    case "--config-dir" where !args.isEmpty: configDir = URL(fileURLWithPath: args.removeFirst(), isDirectory: true)
    default: usage(); exit(2)
    }
}

struct Row {
    var probe: String
    var outcome: String
    var status: String = "-"
    var detail: String = "-"
    var requestId: String = "-"
    var seconds: Double = 0
}

/// Raw SSE of the turns made by the current probe, redacted on write.
final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var chunks: [String] = []
    func add(_ s: String) { lock.lock(); chunks.append(s); lock.unlock() }
    func take() -> String { lock.lock(); defer { lock.unlock() }; let c = chunks; chunks = []; return c.joined(separator: "\n") }
}

let store = ChatGPTCredentialStore(configDir: configDir)
let endpoints = ChatGPTEndpoints.production
let auth = ChatGPTAuth(store: store, endpoints: endpoints, http: URLSessionHTTP())

guard case .signedIn(_, _, let planUsage, _) = await auth.status() else {
    print("not signed in — sign in from Centipede's Settings first")
    exit(1)
}
guard planUsage else {
    print("signed in without plan usage — sign in again from Centipede's Settings")
    exit(1)
}

let recorder = Recorder()
/// The signed-in account's current tokens (they rotate on refresh).
func currentSecrets() -> [String] {
    guard let creds = try? store.load(), let sub = creds.selectedSubject, let account = creds.accounts[sub] else {
        return []
    }
    return [account.tokens?.accessToken, account.tokens?.refreshToken, account.idToken].compactMap { $0 }
}

var knownSecrets = Set(currentSecrets())
if recordDir != nil {
    if knownSecrets.isEmpty {
        print("cannot record: no credentials to redact against")
        exit(1)
    }
    do { try SecureFile.ensureDirectory(recordDir!) } catch {
        print("cannot create the record directory"); exit(1)
    }
}

let provider: ChatGPTProvider
if recordDir != nil {
    provider = ChatGPTProvider(auth: auth, endpoints: endpoints, streamTap: { recorder.add($0) })
} else {
    provider = ChatGPTProvider(auth: auth, endpoints: endpoints)
}

func describe(_ error: Error) -> (status: String, detail: String, requestId: String, isAPI4xx: Bool, planLimit: Bool) {
    guard let e = error as? ChatGPTError else { return ("-", "error", "-", false, false) }
    switch e {
    case .api(let status, let code, let param, let rid):
        let detail = [code, param].compactMap { $0 }.joined(separator: "/")
        let limit = status == 429 || (code ?? "").contains("usage_limit") || (code ?? "").contains("plan_limit")
        return (String(status), detail.isEmpty ? "-" : detail, rid ?? "-", (400..<500).contains(status), limit)
    case .admission(let s): return (String(s), "admission", "-", false, false)
    case .server(let s): return (String(s), "server", "-", false, false)
    case .streamFailed(let code): return ("-", "stream_failed/" + (code ?? "-"), "-", false, false)
    default: return ("-", String(describing: e), "-", false, false)
    }
}

let tools = [ToolSpec(name: "now_playing", description: "What is playing now",
                      parameters: .object(["type": .string("object"),
                                           "properties": .object([:]),
                                           "required": .array([]),
                                           "additionalProperties": .bool(false)]))]

func makeRequest(_ model: String, _ input: [InputItem], effort: String? = nil,
                 include: Bool = false, parallel: Bool? = nil) -> TurnRequest {
    TurnRequest(model: model, instructions: "You control a music player. Be brief.", input: input,
                namespace: "centipede", namespaceDescription: "Roon playback controls", tools: tools,
                reasoningEffort: effort, includeEncryptedReasoning: include, parallelToolCalls: parallel)
}

enum ProbeFailure: Error { case unexpected(String) }

/// Two-round tool conversation: expects a function_call, answers it, expects text.
func toolProbe(_ model: String, effort: String? = nil, include: Bool = false, parallel: Bool? = nil) async throws -> String? {
    let prompt = InputItem.userText("What is playing right now? Use the now_playing tool.")
    let first = try await provider.turn(makeRequest(model, [prompt], effort: effort, include: include, parallel: parallel))
    guard let call = first.calls.first else { throw ProbeFailure.unexpected("no function_call") }
    var input: [InputItem] = [prompt]
    if include { input += first.reasoning.map { .raw($0) } }
    input.append(.functionCall(callId: call.callId, namespace: call.namespace, name: call.name, arguments: call.arguments))
    input.append(.functionCallOutput(callId: call.callId, output: #"{"track":"Test"}"#))
    let second = try await provider.turn(makeRequest(model, input, effort: effort, include: include, parallel: parallel))
    guard !second.text.isEmpty else { throw ProbeFailure.unexpected("no text after tool output") }
    return second.requestId ?? first.requestId
}

var rows: [Row] = []
var failed = false
var stoppedAtLimit = false

@MainActor func run(_ name: String, rejectable: Bool, _ body: () async throws -> String?) async {
    guard !stoppedAtLimit else { return }
    _ = recorder.take()
    let start = Date()
    var row = Row(probe: name, outcome: "accepted")
    do {
        if let rid = try await body() { row.requestId = rid }
        row.status = "200"
    } catch {
        let d = describe(error)
        row.status = d.status; row.detail = d.detail; row.requestId = d.requestId
        if d.planLimit {
            row.outcome = "plan limit"; failed = true; stoppedAtLimit = true
        } else if rejectable && d.isAPI4xx {
            row.outcome = "rejected"
        } else {
            row.outcome = "FAILED"; failed = true
            if let f = error as? ProbeFailure, case .unexpected(let why) = f { row.detail = why }
        }
    }
    row.seconds = Date().timeIntervalSince(start)
    rows.append(row)
    if let dir = recordDir {
        let sse = recorder.take()
        if !sse.isEmpty {
            knownSecrets.formUnion(currentSecrets())
            let text = GoldenRedactor.redact(sse: sse, secrets: Array(knownSecrets))
            if GoldenRedactor.looksLeaky(text) {
                print("refusing to write \(name).sse: it still looks like it holds a token or email")
                failed = true
            } else {
                do { try SecureFile.write(Data(text.utf8), to: dir.appendingPathComponent("\(name).sse")) } catch {
                    print("could not write \(name).sse")
                    failed = true
                }
            }
        }
    }
}

var models: [ChatGPTModel] = []
await run("models", rejectable: false) {
    models = try await provider.listModels()
    guard !models.isEmpty else { throw ProbeFailure.unexpected("no listed models") }
    return nil
}
let chosen = model ?? ChatGPTModelDefault.pick(models)?.slug
if let chosen {
    await run("text", rejectable: false) {
        let r = try await provider.turn(makeRequest(chosen, [.userText("Say exactly: ok")]))
        print("text reply contained \"ok\": \(r.text.lowercased().contains("ok"))")
        return r.requestId
    }
    await run("tool", rejectable: false) { try await toolProbe(chosen) }
    await run("effort", rejectable: true) { try await toolProbe(chosen, effort: "low") }
    await run("include", rejectable: true) { try await toolProbe(chosen, include: true) }
    await run("parallel", rejectable: true) { try await toolProbe(chosen, parallel: false) }
} else if !failed {
    failed = true
}

func pad(_ s: String, _ n: Int) -> String { s.count >= n ? s : s + String(repeating: " ", count: n - s.count) }
print(pad("probe", 10) + pad("result", 12) + pad("status", 8) + pad("code/param", 34) + pad("request id", 40) + "secs")
for r in rows {
    print(pad(r.probe, 10) + pad(r.outcome, 12) + pad(r.status, 8) + pad(r.detail, 34) + pad(r.requestId, 40)
          + String(format: "%.1f", r.seconds))
}
if stoppedAtLimit { print("stopped at the first plan limit; remaining probes skipped") }
exit(failed ? 1 : 0)
