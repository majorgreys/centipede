// swift-tools-version: 5.10
import PackageDescription

// Everything Centipede-specific on top of the standalone RoonKit and
// HQPlayerKit packages: shared config/paths/history/library code
// (CentipedeCore), the Last.fm and ListenBrainz clients, the `centipede` CLI and the
// `centipede-mcp` server.
let package = Package(
    name: "CentipedeKit",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "LastFM", targets: ["LastFM"]),
        .library(name: "ListenBrainz", targets: ["ListenBrainz"]),
        .library(name: "CentipedeCore", targets: ["CentipedeCore"]),
        .library(name: "CentipedeHub", targets: ["CentipedeHub"]),
        .library(name: "CentipedeAsk", targets: ["CentipedeAsk"]),
        .library(name: "CentipedeHubClient", targets: ["CentipedeHubClient"]),
        .library(name: "CentipedeTools", targets: ["CentipedeTools"]),
        .executable(name: "centipede", targets: ["CentipedeCLI"]),
        .executable(name: "centipede-mcp", targets: ["CentipedeMCP"]),
        // Developer tool, never installed (see `make ask-smoke`).
        .executable(name: "centipede-ask-smoke", targets: ["CentipedeAskSmoke"]),
    ],
    dependencies: [
        .package(url: "https://github.com/majorgreys/RoonKit.git", from: "0.5.0"),
        .package(url: "https://github.com/majorgreys/HQPlayerKit.git", from: "0.1.1"),
        .package(url: "https://github.com/modelcontextprotocol/swift-sdk.git", from: "0.11.0"),
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.0.0"),
        .package(url: "https://github.com/apple/swift-log.git", from: "1.5.0"),
        .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.5.0"),
    ],
    targets: [
        .target(name: "LastFM"),
        // Hand-written Responses API request types (no generated code).
        .target(name: "OpenAIResponses", dependencies: ["CentipedeCore"]),
        .testTarget(name: "OpenAIResponsesTests", dependencies: ["OpenAIResponses", "CentipedeCore"]),
        .target(name: "ListenBrainz"),
        .testTarget(name: "ListenBrainzTests", dependencies: ["ListenBrainz"]),
        // Shared by the app, the CLI and the MCP server: config.json schema
        // (CentipedeConfig), ~/.config/centipede paths (CentipedePaths),
        // history JSONL log, library cache, moods reader.
        .target(
            name: "CentipedeCore",
            dependencies: [.product(name: "RoonKit", package: "RoonKit")]
        ),
        // The "ask" feature: ChatGPT sign-in, credential store, Responses client,
        // and the tool loop over CentipedeTools.
        .target(
            name: "CentipedeAsk",
            dependencies: [
                "CentipedeCore",
                "CentipedeHub",
                "CentipedeTools",
                "OpenAIResponses",
                .product(name: "RoonKit", package: "RoonKit"),
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
                .product(name: "NIOHTTP1", package: "swift-nio"),
            ]
        ),
        // Scripted local server standing in for OpenAI in tests. Not a product.
        .target(
            name: "OpenAIMock",
            dependencies: [
                "CentipedeCore",
                "OpenAIResponses",
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
                .product(name: "NIOHTTP1", package: "swift-nio"),
                .product(name: "NIOConcurrencyHelpers", package: "swift-nio"),
            ]
        ),
        // Developer-only live probe of the ChatGPT route (`make ask-smoke`).
        // Not a product and not installed.
        .executableTarget(
            name: "CentipedeAskSmoke",
            dependencies: ["CentipedeAsk", "CentipedeCore", "OpenAIResponses"]
        ),
        .testTarget(
            name: "CentipedeAskTests",
            dependencies: [
                "CentipedeAsk", "CentipedeCore", "CentipedeHub", "CentipedeTools", "OpenAIResponses", "OpenAIMock",
            ],
            resources: [.copy("Goldens")]
        ),
        // The embedded hub: API contract (models, routes, events, errors)
        // today; server and Roon/HQPlayer/Last.fm wiring in later tasks.
        .target(
            name: "CentipedeHub",
            dependencies: [
                .product(name: "RoonKit", package: "RoonKit"),
                .product(name: "HQPlayerKit", package: "HQPlayerKit"),
                "LastFM",
                "ListenBrainz",
                "CentipedeCore",
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
                .product(name: "NIOHTTP1", package: "swift-nio"),
                .product(name: "NIOWebSocket", package: "swift-nio"),
            ]
        ),
        .testTarget(
            name: "CentipedeHubTests",
            dependencies: [
                "CentipedeHub",
                "CentipedeCore",
                "LastFM",
                // AskEndToEndTests: hub → AskService → ChatGPTProvider → mock OpenAI.
                "CentipedeAsk",
                "CentipedeHubClient",
                "CentipedeTools",
                "OpenAIMock",
                "OpenAIResponses",
                .product(name: "RoonKit", package: "RoonKit"),
                .product(name: "HQPlayerKit", package: "HQPlayerKit"),
            ]
        ),
        // HTTP client for the embedded hub, used by the CLI and the MCP server.
        .target(
            name: "CentipedeHubClient",
            dependencies: ["CentipedeHub", "CentipedeCore"]
        ),
        .testTarget(
            name: "CentipedeHubClientTests",
            dependencies: [
                "CentipedeHubClient",
                "CentipedeHub",
                "CentipedeCore",
                "LastFM",
                .product(name: "RoonKit", package: "RoonKit"),
                .product(name: "HQPlayerKit", package: "HQPlayerKit"),
            ]
        ),
        // The tool catalog shared by the MCP server and the "ask" feature.
        // Never imports MCP; handlers take `any HubAPI`.
        .target(
            name: "CentipedeTools",
            dependencies: ["CentipedeCore", "CentipedeHub", "CentipedeHubClient"]
        ),
        // Every `centipede` subcommand, as a library so tests can run them
        // in-process. They only talk to the embedded hub (CentipedeHubClient).
        .target(
            name: "CentipedeCLICommands",
            dependencies: [
                "CentipedeHub",
                "CentipedeHubClient",
                "CentipedeCore",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ]
        ),
        // Thin executable: `main` only.
        .executableTarget(
            name: "CentipedeCLI",
            dependencies: ["CentipedeCLICommands"],
            // Info.plist is wired into the binary via the linker (see
            // linkerSettings below); excluded from sources so SPM doesn't
            // try to treat it as a bundled resource.
            exclude: ["Info.plist"],
            // Embed Info.plist as a __TEXT,__info_plist Mach-O section. The
            // CLI no longer touches the network beyond loopback, so it has
            // no Local Network keys; the plist just carries the identifier
            // and version. The path is relative to this package's root.
            linkerSettings: [
                .unsafeFlags([
                    "-Xlinker", "-sectcreate",
                    "-Xlinker", "__TEXT",
                    "-Xlinker", "__info_plist",
                    "-Xlinker", "Sources/CentipedeCLI/Info.plist",
                ])
            ]
        ),
        .testTarget(
            name: "CentipedeCLITests",
            dependencies: [
                "CentipedeCLICommands",
                "CentipedeCLI",
                "CentipedeHub",
                "CentipedeHubClient",
                "CentipedeCore",
                "LastFM",
                .product(name: "RoonKit", package: "RoonKit"),
                .product(name: "HQPlayerKit", package: "HQPlayerKit"),
            ]
        ),
        .executableTarget(
            name: "CentipedeMCP",
            dependencies: [
                "CentipedeCore",
                "CentipedeTools",
                "CentipedeHub",
                "CentipedeHubClient",
                .product(name: "MCP", package: "swift-sdk"),
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
                .product(name: "NIOHTTP1", package: "swift-nio"),
                .product(name: "Logging", package: "swift-log"),
            ],
            exclude: ["Info.plist"],
            linkerSettings: [
                .unsafeFlags([
                    "-Xlinker", "-sectcreate",
                    "-Xlinker", "__TEXT",
                    "-Xlinker", "__info_plist",
                    "-Xlinker", "Sources/CentipedeMCP/Info.plist",
                ])
            ]
        ),
        .testTarget(
            name: "CentipedeMCPTests",
            dependencies: [
                "CentipedeMCP",
                "CentipedeTools",
                "CentipedeHub",
                "CentipedeHubClient",
                "CentipedeCore",
                "LastFM",
                .product(name: "RoonKit", package: "RoonKit"),
                .product(name: "HQPlayerKit", package: "HQPlayerKit"),
                .product(name: "MCP", package: "swift-sdk"),
            ]
        ),
    ]
)
