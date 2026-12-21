import XCTest
import CentipedeCore

final class SecureFileTests: XCTestCase {
    func testWriteCreatesPrivateFileInPrivateDir() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sf-\(UUID().uuidString)/sub")
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        let file = dir.appendingPathComponent("x.json")
        try SecureFile.write(Data("a".utf8), to: file)
        try SecureFile.write(Data("b".utf8), to: file)
        XCTAssertEqual(try String(contentsOf: file), "b")
        let fm = FileManager.default
        XCTAssertEqual(try fm.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int, 0o600)
        XCTAssertEqual(try fm.attributesOfItem(atPath: dir.path)[.posixPermissions] as? Int, 0o700)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: dir.path), ["x.json"])
    }
}
