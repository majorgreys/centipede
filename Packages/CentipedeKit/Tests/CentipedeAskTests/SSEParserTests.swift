import XCTest
@testable import CentipedeAsk

final class SSEParserTests: XCTestCase {
    private func parse(_ input: [UInt8]) -> [String] {
        var p = SSEParser()
        var out: [String] = []
        for b in input { if let e = p.feed(byte: b) { out.append(e) } }
        if let e = p.finish() { out.append(e) }
        return out
    }

    private func check(_ raw: String, _ expected: [String], file: StaticString = #filePath, line: UInt = #line) {
        let bytes = Array(raw.utf8)
        XCTAssertEqual(parse(bytes), expected, "whole", file: file, line: line)
        // One byte at a time must give the same events: feeding is per byte,
        // so also split at every possible boundary into two feeds of one parser.
        for cut in 0...bytes.count {
            var p = SSEParser()
            var out: [String] = []
            for b in bytes[..<cut] { if let e = p.feed(byte: b) { out.append(e) } }
            for b in bytes[cut...] { if let e = p.feed(byte: b) { out.append(e) } }
            if let e = p.finish() { out.append(e) }
            XCTAssertEqual(out, expected, "cut \(cut)", file: file, line: line)
        }
    }

    func testLF() { check("data: a\n\ndata: b\n\n", ["a", "b"]) }
    func testCRLF() { check("data: a\r\n\r\ndata: b\r\n\r\n", ["a", "b"]) }
    func testBareCR() { check("data: a\r\rdata: b\r\r", ["a", "b"]) }
    func testMixedEndings() { check("data: a\r\n\ndata: b\n\r\n", ["a", "b"]) }
    func testMultiLineData() { check("data: a\ndata: b\n\n", ["a\nb"]) }
    func testNoSpaceAfterColon() { check("data:a\n\n", ["a"]) }
    func testOnlyOneSpaceStripped() { check("data:  a\n\n", [" a"]) }
    func testIgnoredFields() {
        check("event: x\nid: 1\nretry: 5\n: comment\ndata: a\n\n", ["a"])
    }
    func testDoneIgnored() { check("data: [DONE]\n\ndata: a\n\n", ["a"]) }
    func testEOFWithoutBlankLine() { check("data: a\n", ["a"]) }
    func testUnterminatedLastLine() { check("data: a", ["a"]) }
    func testBOM() { check("\u{FEFF}data: a\n\n", ["a"]) }
    func testBareDataFieldIsEmptyEvent() { check("data\n\n", [""]) }
    func testBlankLinesAloneDispatchNothing() { check("\n\n\r\n", []) }
    func testEventWithoutDataDispatchesNothing() { check("event: x\n\n", []) }
    func testMultibyteSplit() { check("data: caf\u{E9}\n\n", ["caf\u{E9}"]) }
}
