import Foundation
import MCP
import CentipedeCore

// centipede-mcp is a thin client of the embedded hub in Centipede.app: it
// holds no Roon connection, token or library of its own. Every tool call
// reads hub.json afresh and talks to the hub over loopback HTTP (see
// Tools.swift). `--http` only changes how Claude reaches *this* process.

func die(_ message: String) -> Never {
    fputs("[centipede-mcp] ERROR: \(message)\n", stderr)
    exit(1)
}

func log(_ message: String) {
    fputs("[centipede-mcp] \(message)\n", stderr)
    fflush(stderr)
}

// Allow overriding the config path via env var (useful for testing without
// touching the real ~/.config/centipede/config.json). hub.json lives next to it.
let configPath: URL
if let envPath = ProcessInfo.processInfo.environment["CENTIPEDE_CONFIG"] {
    configPath = URL(fileURLWithPath: envPath)
} else {
    configPath = CentipedeConfig.defaultPath
}
let config = CentipedeConfig.load(from: configPath)

// The containing Centipede.app's version when bundled, else "dev".
let mcpVersion = CLIVersion.current()

// SIGINT/SIGTERM: nothing to tear down, just leave quietly.
private func installShutdownHandler(signals: [Int32] = [SIGINT, SIGTERM]) -> [DispatchSourceSignal] {
    signals.map { sig in
        signal(sig, SIG_IGN)
        let src = DispatchSource.makeSignalSource(signal: sig, queue: .global())
        src.setEventHandler {
            log("Received signal \(sig); shutting down…")
            exit(0)
        }
        src.resume()
        return src
    }
}

// Hold the signal sources alive for the lifetime of the process.
let signalSources = installShutdownHandler()
_ = signalSources  // suppress 'never read' warning

/// A fresh MCP `Server` wired to `dispatch`.
func makeServer() async -> Server {
    let s = Server(
        name: "centipede-mcp",
        version: mcpVersion,
        capabilities: Server.Capabilities(
            // The listens_* tools come and go with their config files.
            tools: .init(listChanged: true)
        )
    )
    await s.withMethodHandler(ListTools.self) { _ in
        ListTools.Result(tools: visibleTools(configDir: MCPRuntime.configDir))
    }
    await s.withMethodHandler(CallTool.self) { params in
        await dispatch(params: params)
    }
    return s
}

// Select transport: HTTP+SSE or stdio (default)
let useHTTP = ProcessInfo.processInfo.environment["CENTIPEDE_MCP_HTTP"] == "1"
    || CommandLine.arguments.contains("--http")

if useHTTP {
    guard let port = config.mcpHttpPort, let token = config.mcpAuthToken, !token.isEmpty else {
        die(
            "HTTP mode requires mcpHttpPort and mcpAuthToken in \(configPath.path). "
            + "Add them to your config file, e.g.:\n"
            + "  \"mcpHttpPort\": 8443,\n"
            + "  \"mcpAuthToken\": \"<openssl rand -hex 32>\""
        )
    }

    log("MCP server ready on HTTP port \(port) (endpoint: /mcp).")

    let httpServer = CentipedeHTTPServer(
        configuration: CentipedeHTTPServer.Configuration(
            port: port,
            authToken: token
        ),
        serverFactory: { _, _ in
            // Each new MCP session gets its own Server instance.
            await makeServer()
        }
    )

    let watcher = ConfigWatcher(configDir: MCPRuntime.configDir) { sources in
        log("listening services now: \(sources.map(\.rawValue)); telling clients the tool list changed")
        Task {
            for server in await httpServer.allServers() {
                try? await server.notify(ToolListChangedNotification.message())
            }
        }
    }
    watcher.start()

    try await httpServer.start()
    // Keeps the watcher alive while the server runs: nothing else holds it
    // strongly, and Swift may release a local after its last use.
    watcher.stop()
} else {
    log("MCP server ready on stdio.")
    let server = await makeServer()
    let transport = StdioTransport()
    try await server.start(transport: transport)
    let watcher = ConfigWatcher(configDir: MCPRuntime.configDir) { sources in
        log("listening services now: \(sources.map(\.rawValue)); telling the client the tool list changed")
        Task { try? await server.notify(ToolListChangedNotification.message()) }
    }
    watcher.start()
    await server.waitUntilCompleted()
    watcher.stop()  // keeps the watcher alive until here (see above)
}
