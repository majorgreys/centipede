import ArgumentParser
import Foundation
import CentipedeCore

/// `centipede skill …`: the agent skill that teaches AI agents (Claude Code and
/// others that read SKILL.md) how to drive this CLI. Never touches Roon.
struct SkillCmd: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "skill",
        abstract: "Show or install the agent skill (SKILL.md) for driving centipede from an AI agent.",
        subcommands: [SkillShow.self, SkillInstall.self]
    )
}

struct SkillShow: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "show",
        abstract: "Print the agent skill (SKILL.md) to stdout."
    )

    func run() throws {
        print(AgentSkill.markdown)
    }
}

struct SkillInstall: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "install",
        abstract: "Install the agent skill to ~/.claude/skills/centipede/SKILL.md.",
        discussion: """
            Rewrites the file only when its text changed, so it is safe to run
            after every CLI update. Use --dir for another agent's skills
            directory (the file is always named SKILL.md inside it).
            """
    )

    @Option(help: "Directory to install into (default: ~/.claude/skills/centipede).")
    var dir: String?

    func run() throws {
        let target = dir.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true) }
            ?? AgentSkill.defaultDirectory()
        let result = try AgentSkill.install(into: target)
        switch result.outcome {
        case .created: print("installed \(result.path.path)")
        case .updated: print("updated \(result.path.path)")
        case .unchanged: print("up to date \(result.path.path)")
        }
    }
}
