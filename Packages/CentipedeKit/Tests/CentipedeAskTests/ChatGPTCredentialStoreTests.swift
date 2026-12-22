import XCTest
@testable import CentipedeAsk

final class ChatGPTCredentialStoreTests: XCTestCase {
    var dir: URL!
    var store: ChatGPTCredentialStore!

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("cgs-\(UUID().uuidString)/centipede")
        store = ChatGPTCredentialStore(configDir: dir)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }

    private func account() -> ChatGPTAccount {
        let t = ChatGPTTokens(accessToken: "AT-secret", refreshToken: "RT-secret", tokenType: "Bearer",
                              expiresAt: Date(timeIntervalSince1970: 2_000_000_000),
                              earliestRefreshAt: Date(timeIntervalSince1970: 1_900_000_000),
                              scopes: ["openid", "chatgpt.tokens.use.direct"],
                              savedAt: Date(timeIntervalSince1970: 1_800_000_000))
        return ChatGPTAccount(subject: "sub1", issuer: "https://auth.openai.com", clientId: "cid",
                              email: "me@example.com", idToken: "IDT-secret", tokens: t)
    }

    func testFirstLoadCreatesStableHostId() throws {
        let a = try store.load(), b = try store.load()
        XCTAssertEqual(a.hostId, b.hostId)
        XCTAssertNotNil(a.hostId.range(of: "^urn:uuid:[0-9a-f-]{36}$", options: .regularExpression))
    }

    func testLoadIfPresentNeverCreatesTheFile() throws {
        XCTAssertNil(try store.loadIfPresent())
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.fileURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.path))
        let saved = try store.load()
        XCTAssertEqual(try store.loadIfPresent(), saved)
    }

    func testLoadIfPresentLeavesACorruptFileAlone() throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("{not json".utf8).write(to: store.fileURL)
        XCTAssertNil(try store.loadIfPresent())
        XCTAssertEqual(try Data(contentsOf: store.fileURL), Data("{not json".utf8))
    }

    func testFileAndDirModes() throws {
        var c = try store.load()
        c.model = "m"
        try store.save(c)
        let fm = FileManager.default
        XCTAssertEqual(try fm.attributesOfItem(atPath: store.fileURL.path)[.posixPermissions] as? Int, 0o600)
        XCTAssertEqual(try fm.attributesOfItem(atPath: dir.path)[.posixPermissions] as? Int, 0o700)
    }

    func testRoundTrip() throws {
        var c = try store.load()
        let a = account()
        c.accounts[a.subject] = a
        c.selectedSubject = a.subject
        c.model = "gpt-x"
        try store.save(c)
        XCTAssertEqual(try store.load(), c)
        XCTAssertTrue(c.accounts["sub1"]!.planUsageEnabled)
    }

    func test_accountWithoutPlanDecodes() throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let json = """
        {"host_id":"urn:uuid:00000000-0000-0000-0000-000000000000","selected_subject":"s",
         "accounts":{"s":{"subject":"s","issuer":"https://auth.openai.com","client_id":"cid","email":"a@b.c"}}}
        """
        try Data(json.utf8).write(to: store.fileURL)
        let loaded = try XCTUnwrap(try store.loadIfPresent())
        XCTAssertEqual(loaded.accounts["s"]?.clientId, "cid")
        XCTAssertNil(loaded.accounts["s"]?.plan)
    }

    func testDescriptionsRedactTokens() {
        let a = account()
        for s in [String(describing: a), String(reflecting: a), String(describing: a.tokens!), String(reflecting: a.tokens!)] {
            for secret in ["AT-secret", "RT-secret", "IDT-secret"] { XCTAssertFalse(s.contains(secret)) }
            XCTAssertTrue(s.contains("<redacted>"))
        }
    }

    func testCorruptFileIsMovedAsideAndSignedOut() throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("{not json".utf8).write(to: store.fileURL)
        let c = try store.load()
        XCTAssertTrue(c.accounts.isEmpty)
        XCTAssertNotNil(c.hostId.range(of: "^urn:uuid:", options: .regularExpression))
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertTrue(names.contains { $0.hasPrefix("chatgpt.json.corrupt-") }, "\(names)")
        XCTAssertEqual(try store.load(), c)
    }

    func testConcurrentFirstLoadsAgreeOnHostId() {
        let results = Log()
        DispatchQueue.concurrentPerform(iterations: 8) { _ in
            let s = ChatGPTCredentialStore(configDir: dir)
            results.add((try? s.load().hostId) ?? "error")
        }
        XCTAssertEqual(Set(results.items).count, 1, "\(results.items)")
        XCTAssertNotEqual(results.items.first, "error")
    }

    func testCorruptBackupNameCollisionKeepsOldBackup() throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for i in 0..<3 {
            try Data("{bad\(i)".utf8).write(to: store.fileURL)
            _ = try store.load()
            try FileManager.default.removeItem(at: store.fileURL)
        }
        let backups = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            .filter { $0.hasPrefix("chatgpt.json.corrupt-") }
        XCTAssertEqual(backups.count, 3, "\(backups)")
    }

    func testWithLockExcludesSecondLocker() throws {
        let log = Log()
        let entered = DispatchSemaphore(value: 0)
        let done = expectation(description: "second")
        try store.withLock {
            let store = self.store!
            Thread.detachNewThread {
                entered.signal()
                try? store.withLock { log.add("second") }
                done.fulfill()
            }
            entered.wait()
            Thread.sleep(forTimeInterval: 0.3)
            log.add("first")
        }
        wait(for: [done], timeout: 5)
        XCTAssertEqual(log.items, ["first", "second"])
    }
}

private final class Log: @unchecked Sendable {
    private let lock = NSLock()
    private var _items: [String] = []
    func add(_ s: String) { lock.lock(); _items.append(s); lock.unlock() }
    var items: [String] { lock.lock(); defer { lock.unlock() }; return _items }
}
