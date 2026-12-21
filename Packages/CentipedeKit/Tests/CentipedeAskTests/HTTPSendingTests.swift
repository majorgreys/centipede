import XCTest
import OpenAIResponses
import OpenAIMock
@testable import CentipedeAsk

final class HTTPSendingTests: XCTestCase {
    private var servers: [OpenAIMockServer] = []

    private func startServer() async throws -> OpenAIMockServer {
        let s = try await OpenAIMockServer.start()
        servers.append(s)
        return s
    }

    override func tearDown() async throws {
        for s in servers { await s.stop() }
        servers = []
    }

    func testRedirectIsRefusedAndReturned() async throws {
        let server = try await startServer()
        server.on("GET", "/start", .redirect(to: "/target"))
        server.on("GET", "/target", .json(status: 200, .object([:])))
        let (_, response) = try await URLSessionHTTP().send(URLRequest(url: server.baseURL.appendingPathComponent("start")))
        XCTAssertEqual(response.statusCode, 302)
        XCTAssertEqual(server.requests("/target").count, 0)
    }

    func testTransportFailureMapsToNetwork() async throws {
        let server = try await OpenAIMockServer.start()
        let url = server.baseURL.appendingPathComponent("x")
        await server.stop()
        do {
            _ = try await URLSessionHTTP().send(URLRequest(url: url))
            XCTFail("expected failure")
        } catch {
            XCTAssertEqual(error as? ChatGPTError, .network)
        }
    }

    func testCancellationIsNotNetworkError() async throws {
        let server = try await startServer()
        server.on("GET", "/hang", .hang)
        let url = server.baseURL.appendingPathComponent("hang")
        let task = Task { try await URLSessionHTTP().send(URLRequest(url: url)) }
        try await Task.sleep(nanoseconds: 300_000_000)
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("expected cancellation")
        } catch {
            XCTAssertTrue(error is CancellationError, "got \(error)")
        }
    }
}
