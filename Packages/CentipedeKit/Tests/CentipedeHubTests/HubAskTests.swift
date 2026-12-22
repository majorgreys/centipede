import Foundation
import XCTest
import RoonKit
import CentipedeCore
@testable import CentipedeHub

/// The hub hands asks to an injected `AskHandling` (held weakly), resolving
/// the zone first, and reports the handler's sign-in state in `health()`.
final class HubAskTests: XCTestCase {
    private var dir: URL!
    private var fake: FakeRoon!
    private var hub: Hub!
    private var server: HubServer?

    // `z2` first, so "first playing" and "first zone" differ.
    private let z2 = HubFixtures.zone(id: "z2", name: "Study", state: "stopped", outputs: [(id: "o2", name: "Study DAC")])
    private let z1 = HubFixtures.zone(id: "z1", name: "Office", state: "playing", track: "Crescent",
                                      outputs: [(id: "o1", name: "Office Speaker")])

    override func setUp() async throws {
        dir = try HubFixtures.tempDir()
        fake = FakeRoon()
        hub = HubFixtures.makeHub(fake, configDir: dir)
        fake.setConnected()
        fake.sendZones([z2, z1])
        let hub = hub!
        await eventually { ((try? await hub.zones()) ?? []).count == 2 }
    }

    override func tearDown() async throws {
        server?.stop()
        server = nil
        try? FileManager.default.removeItem(at: dir)
    }

    func test_noHandlerIsNotSignedIn() async throws {
        let r = try await hub.ask(AskRequest(text: "x", zone: nil))
        XCTAssertEqual(r, .failed(.notSignedIn))
        let health = try await hub.health()
        XCTAssertNil(health.ask)
    }

    func test_noHandlerConfirmIsNotFound() async throws {
        do {
            _ = try await hub.askConfirm(AskConfirmRequest(id: "p1", choice: .run))
            XCTFail("expected not_found")
        } catch let e as HubError {
            XCTAssertEqual(e, HubError.planGone)
        }
        XCTAssertEqual(HubError.planGone, HubError(.notFound, "That plan expired or was replaced."))
    }

    /// The in-process path (the popover) gets the router's text rule: trimmed,
    /// empty or over 1000 characters is `400`, checked before anything else.
    func test_askTextRuleInProcess() async throws {
        for text in ["", "   ", " \n\t ", String(repeating: "a", count: 1001)] {
            do {
                _ = try await hub.ask(AskRequest(text: text, zone: nil))
                XCTFail("expected bad_request for \(text.count) characters")
            } catch let e as HubError {
                XCTAssertEqual(e.code, .badRequest)
            }
        }
        let handler = RecordingAskHandler()
        await hub.setAskHandler(handler)
        for text in ["  ", String(repeating: "b", count: 1001)] {
            do {
                _ = try await hub.ask(AskRequest(text: text, zone: "z1"))
                XCTFail("expected bad_request")
            } catch let e as HubError {
                XCTAssertEqual(e.code, .badRequest)
            }
        }
        _ = try await hub.ask(AskRequest(text: " " + String(repeating: "c", count: 1000) + " ", zone: "z1"))
        let asks = await handler.asks
        XCTAssertEqual(asks, [AskRequest(text: String(repeating: "c", count: 1000), zone: "z1")])
    }

    func test_zoneResolvedBeforeHandler() async throws {
        let handler = RecordingAskHandler()
        await hub.setAskHandler(handler)

        _ = try await hub.ask(AskRequest(text: "  play something \n", zone: nil))
        _ = try await hub.ask(AskRequest(text: "louder", zone: "z2"))
        // An output id names its zone.
        _ = try await hub.ask(AskRequest(text: "quieter", zone: "o1"))
        do {
            _ = try await hub.ask(AskRequest(text: "x", zone: "nope"))
            XCTFail("expected not_found")
        } catch let e as HubError {
            XCTAssertEqual(e.code, .notFound)
        }
        let asks = await handler.asks
        XCTAssertEqual(asks, [
            AskRequest(text: "play something", zone: "z1"),
            AskRequest(text: "louder", zone: "z2"),
            AskRequest(text: "quieter", zone: "z1"),
        ])
    }

    func test_noZonesIsNotFound() async throws {
        let handler = RecordingAskHandler()
        await hub.setAskHandler(handler)
        fake.sendZones([])
        let hub = hub!
        await eventually { (try? await hub.zones())?.isEmpty == true }
        do {
            _ = try await hub.ask(AskRequest(text: "x"))
            XCTFail("expected not_found")
        } catch let e as HubError {
            XCTAssertEqual(e.code, .notFound)
            XCTAssertEqual(e.message, "no zones available")
        }
        let asks = await handler.asks
        XCTAssertEqual(asks, [])
    }

    func test_confirmGoesToHandler() async throws {
        let handler = RecordingAskHandler()
        await hub.setAskHandler(handler)
        let r = try await hub.askConfirm(AskConfirmRequest(id: "p1", choice: .queue))
        XCTAssertEqual(r, handler.result)
        let confirms = await handler.confirms
        XCTAssertEqual(confirms, [AskConfirmRequest(id: "p1", choice: .queue)])
    }

    func test_handlerHeldWeakly() async throws {
        var handler: RecordingAskHandler? = RecordingAskHandler()
        await hub.setAskHandler(handler)
        let first = try await hub.ask(AskRequest(text: "x"))
        XCTAssertEqual(first, handler?.result)
        weak var gone = handler
        handler = nil
        XCTAssertNil(gone)
        let r = try await hub.ask(AskRequest(text: "x"))
        XCTAssertEqual(r, .failed(.notSignedIn))
        let health = try await hub.health()
        XCTAssertNil(health.ask)
    }

    func test_healthCarriesAskFields() async throws {
        let handler = RecordingAskHandler(health: AskHealth(signedIn: true, model: "m"))
        await hub.setAskHandler(handler)
        let health = try await hub.health()
        XCTAssertEqual(health.ask, AskHealth(signedIn: true, model: "m"))

        let token = String(repeating: "cd", count: 32)
        let hub = hub!
        let server = HubServer(api: hub, subscribe: { hub.subscribe() },
                               snapshot: { await hub.eventSnapshot() }, token: token)
        self.server = server
        let port = try await server.start(preferredPort: 0)
        XCTAssertNotEqual(port, HubBootstrap.defaultPort)
        let res = try await rawHTTP(port: port, "GET", "/v1/health",
                                    headers: [("Authorization", "Bearer \(token)")])
        XCTAssertEqual(res.status, 200)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: res.body) as? [String: Any])
        let ask = try XCTUnwrap(json["ask"] as? [String: Any])
        XCTAssertEqual(Set(ask.keys), ["signed_in", "model"])
        XCTAssertEqual(ask["signed_in"] as? Bool, true)
        XCTAssertEqual(ask["model"] as? String, "m")
        let raw = String(decoding: res.body, as: UTF8.self).lowercased()
        for secret in ["email", "token", "access", "refresh", token] {
            XCTAssertFalse(raw.contains(secret), "health JSON mentions \(secret): \(raw)")
        }
    }
}

/// Records what the hub hands it; answers with a fixed result.
private actor RecordingAskHandler: AskHandling {
    nonisolated let result = AskResult(status: .done, message: "ok")
    private let health: AskHealth
    private(set) var asks: [AskRequest] = []
    private(set) var confirms: [AskConfirmRequest] = []

    init(health: AskHealth = AskHealth(signedIn: false)) {
        self.health = health
    }

    func ask(_ request: AskRequest) async -> AskResult {
        asks.append(request)
        return result
    }

    func confirm(_ request: AskConfirmRequest) async throws -> AskResult {
        confirms.append(request)
        return result
    }

    func askHealth() async -> AskHealth { health }
}
