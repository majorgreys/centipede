import Foundation
import HQPlayerKit

extension Hub {
    private var hqConfigFile: URL { configDir.appendingPathComponent("hqplayer.json", isDirectory: false) }

    private func hqConfig() -> HQPlayerConfig {
        HQPlayerConfig.load(from: hqConfigFile) ?? HQPlayerConfig.default
    }

    /// Runs `body` on a fresh connection (like one CLI invocation) and
    /// disconnects afterwards, on every path. Unconfigured → bad_request;
    /// failures → upstream_error. Connect plus `body` get
    /// `timing.hqplayerDeadline`: past it the call throws "didn't answer in
    /// time" without waiting for the stuck read, and the disconnect cancels
    /// its socket. A cancelled caller is answered the same way, with
    /// `CancellationError`. The worker checks for cancellation before
    /// connecting and before `body`, and disconnects again itself when it
    /// ends (disconnect is idempotent), so a worker that outlives the race
    /// never leaves a socket open or runs `body` for a caller that has gone.
    private func withHQPlayer<T: Sendable>(
        _ what: String,
        _ body: @escaping @Sendable (any HQPlayerControlling) async throws -> T
    ) async throws -> T {
        let cfg = hqConfig()
        guard !cfg.host.isEmpty else {
            throw HubError(.badRequest, "HQPlayer isn't configured (~/.config/centipede/hqplayer.json)")
        }
        let client = external.makeHQPlayer(cfg.host, cfg.port ?? HQPlayerClient.defaultPort)
        let outcome = await firstOutcome(within: timing.hqplayerDeadline) {
            do {
                try Task.checkCancellation()
                try await client.connect()
                try Task.checkCancellation()
                let result = try await body(client)
                await client.disconnect()
                return result
            } catch {
                await client.disconnect()
                throw error
            }
        }
        await client.disconnect()
        switch outcome {
        case .finished(.success(let result)):
            return result
        case .finished(.failure(let e as HubError)):
            throw e
        case .finished(.failure(let e as CancellationError)):
            throw e
        case .finished(.failure(let error)):
            throw HubError(.upstreamError, "HQPlayer \(what) failed: \(error.localizedDescription)")
        case .timedOut:
            throw HubError.hqplayerTimedOut
        case .cancelled:
            throw CancellationError()
        }
    }

    public func hqStatus() async throws -> HQStatusInfo {
        try await withHQPlayer("status") { c in
            let s = try await c.statusSnapshot()
            return HQStatusInfo(
                attributes: s.attributes, activeFilter: s.activeFilter, activeShaper: s.activeShaper,
                activeMode: s.activeMode, activeRate: s.activeRate, activeBits: s.activeBits,
                activeChannels: s.activeChannels, state: s.state, position: s.position,
                length: s.length, volume: s.volume)
        }
    }

    public func hqInfo() async throws -> HQInfoResult {
        try await withHQPlayer("info") { c in
            let i = try await c.getInfo()
            return HQInfoResult(engine: i.engine, name: i.name, platform: i.platform,
                                product: i.product, version: i.version)
        }
    }

    /// Reads hqplayer.json only; no HQPlayer connection (an absent file is no profiles).
    public func hqProfiles() async throws -> HQProfiles {
        HQProfiles(profiles: hqConfig().profiles.map {
            HQProfileInfo(name: $0.name, filter: $0.filter, shaping: $0.shaping, mode: $0.mode,
                          rate: $0.rate, volumeLimit: $0.volumeLimit)
        })
    }

    public func hqList(_ kind: HQListKind) async throws -> HQListResult {
        try await withHQPlayer("list \(kind.rawValue)") { c in
            switch kind {
            case .filters:
                return HQListResult(filters: try await c.getFilters().map { HQListItem(index: $0.index, name: $0.name, value: $0.value) })
            case .shapers:
                return HQListResult(shapers: try await c.getShapers().map { HQListItem(index: $0.index, name: $0.name, value: $0.value) })
            case .rates:
                return HQListResult(rates: try await c.getRates())
            case .modes:
                return HQListResult(modes: try await c.getModes())
            }
        }
    }

    public func hqApplyProfile(_ name: String) async throws {
        let cfg = hqConfig()
        guard let profile = cfg.profile(named: name) else {
            let names = cfg.profiles.map(\.name).joined(separator: ", ")
            throw HubError(.notFound, "Unknown HQPlayer profile '\(name)'. Available: \(names.isEmpty ? "(none)" : names)")
        }
        try await withHQPlayer("apply profile") { try await $0.applyProfile(profile) }
    }

    public func hqSet(_ request: HQSetRequest) async throws {
        try await withHQPlayer("set \(request.setting.rawValue)") { c in
            switch request {
            case .volume(let v): try await c.volume(db: v)
            case .filter(let v): try await c.setFilter(value: v)
            case .shaping(let v): try await c.setShaping(value: v)
            case .rate(let v): try await c.setRate(value: v)
            case .mode(let v): try await c.setMode(value: v)
            }
        }
    }

    public func hqTransport(_ command: HQTransportCommand) async throws {
        try await withHQPlayer(command.rawValue) { c in
            switch command {
            case .play: try await c.play()
            case .pause: try await c.pause()
            case .stop: try await c.stop()
            case .next: try await c.next()
            case .previous: try await c.previous()
            }
        }
    }

    public func hqSeek(_ seconds: Int) async throws {
        try await withHQPlayer("seek") { try await $0.seek(seconds: seconds) }
    }
}
