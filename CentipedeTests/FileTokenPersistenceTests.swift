import XCTest
import RoonKit

final class FileTokenPersistenceTests: XCTestCase {
    func test_fileTokenPersistence_roundtrips() async throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("centipede-test-token-\(UUID().uuidString)")
        let store = FileTokenPersistence(path: tmp)

        // Initially nil
        let nilBefore = await store.loadCoreId()
        XCTAssertNil(nilBefore)

        // Store and load
        await store.storeCoreId("test-token-abc")
        let loaded = await store.loadCoreId()
        XCTAssertEqual(loaded, "test-token-abc")

        // Clear
        await store.clear()
        let nilAfter = await store.loadCoreId()
        XCTAssertNil(nilAfter)
    }
}
