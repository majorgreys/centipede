import XCTest
@testable import CentipedeCore

final class AgentSkillTests: XCTestCase {

    private var tmp: URL!

    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("agent-skill-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmp)
    }

    func test_markdown_hasSkillFrontmatter() {
        let md = AgentSkill.markdown
        XCTAssertTrue(md.hasPrefix("---\nname: centipede\ndescription: "))
        XCTAssertTrue(md.contains("\n---\n"))
    }

    func test_markdown_coversTheEssentials() {
        let md = AgentSkill.markdown
        for needle in ["centipede now-playing", "centipede zone list", "centipede play ", "centipede queue show",
                       "centipede search", "exit code 69", "Centipede isn't running", "Settings → Extensions", "ask"] {
            XCTAssertTrue(md.contains(needle), "skill text should mention \(needle)")
        }
    }

    func test_markdown_isHubEra() {
        let md = AgentSkill.markdown
        XCTAssertFalse(md.contains("centipede (cli)"))
        XCTAssertFalse(md.contains("Roon Core not reachable"))
        XCTAssertFalse(md.contains("centipede watch"))
        XCTAssertFalse(md.contains("centipede setup"))
    }

    func test_markdown_coversListens() {
        let md = AgentSkill.markdown
        XCTAssertTrue(md.contains("centipede listens top --type artists --period month"), md)
        XCTAssertTrue(md.contains("listenbrainz.json"))
        XCTAssertTrue(md.contains("lastfm.json"))
        XCTAssertTrue(md.contains("--source"))
        XCTAssertFalse(md.contains("centipede lastfm"))
    }

    func test_install_createsDirectoryAndWritesFile() throws {
        let dir = tmp.appendingPathComponent("skills/centipede")
        let result = try AgentSkill.install(into: dir)
        XCTAssertEqual(result.outcome, .created)
        XCTAssertEqual(result.path.lastPathComponent, "SKILL.md")
        XCTAssertEqual(try String(contentsOf: result.path, encoding: .utf8), AgentSkill.markdown)
    }

    func test_install_isIdempotent() throws {
        let dir = tmp.appendingPathComponent("centipede")
        _ = try AgentSkill.install(into: dir)
        XCTAssertEqual(try AgentSkill.install(into: dir).outcome, .unchanged)
    }

    func test_install_replacesAnOlderCopy() throws {
        let dir = tmp.appendingPathComponent("centipede")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try "old".write(to: dir.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        let result = try AgentSkill.install(into: dir)
        XCTAssertEqual(result.outcome, .updated)
        XCTAssertEqual(try String(contentsOf: result.path, encoding: .utf8), AgentSkill.markdown)
    }

    func test_defaultDirectory_isClaudeSkillsUnderHome() {
        let home = URL(fileURLWithPath: "/Users/someone", isDirectory: true)
        XCTAssertEqual(AgentSkill.defaultDirectory(home: home).path, "/Users/someone/.claude/skills/centipede")
    }
}
