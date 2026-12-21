import XCTest
@testable import CentipedeAsk

final class ChatGPTModelDefaultTests: XCTestCase {
    private func list(_ slugs: [String]) -> [ChatGPTModel] { slugs.map { ChatGPTModel(slug: $0, displayName: $0) } }

    func testPicksNewestLunaFromLiveList() {
        let models = list(["gpt-6.3-astra", "gpt-6.2-astra", "gpt-6.2-sol", "gpt-6.1-terra", "gpt-6.1-sol",
                           "gpt-6-astra", "gpt-6-sol", "gpt-6-luna", "gpt-5.6-luna"])
        XCTAssertEqual(ChatGPTModelDefault.pick(models)?.slug, "gpt-6-luna")
    }

    func testLunaMatchIgnoresCase() {
        XCTAssertEqual(ChatGPTModelDefault.pick(list(["a", "GPT-7-Luna", "b"]))?.slug, "GPT-7-Luna")
    }

    func testWithoutLunaPicksLast() {
        XCTAssertEqual(ChatGPTModelDefault.pick(list(["gpt-a", "gpt-b", "gpt-c"]))?.slug, "gpt-c")
    }

    func testEmptyIsNil() {
        XCTAssertNil(ChatGPTModelDefault.pick([]))
    }
}
