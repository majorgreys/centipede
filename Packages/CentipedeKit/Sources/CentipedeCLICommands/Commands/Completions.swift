import ArgumentParser
import Foundation

struct Completions: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "completions",
        abstract: "Generate a shell completion script.",
        discussion: """
            Writes the completion script for the requested shell to stdout.

              # bash (system-wide)
              centipede completions bash > /usr/local/etc/bash_completion.d/centipede

              # bash (per-user, with bash-completion installed)
              centipede completions bash > ~/.local/share/bash-completion/completions/centipede

              # zsh (drop into a directory on $fpath)
              centipede completions zsh > "${fpath[1]}/_centipede"

              # fish
              centipede completions fish > ~/.config/fish/completions/centipede.fish

            After installing, restart your shell or `source` the file.
            """
    )

    enum Shell: String, ExpressibleByArgument, CaseIterable {
        case bash, zsh, fish
    }

    @Argument(help: ArgumentHelp(
        "Shell to generate completions for.",
        valueName: "shell"
    ))
    var shell: Shell

    func run() throws {
        let kind: CompletionShell
        switch shell {
        case .bash: kind = .bash
        case .zsh:  kind = .zsh
        case .fish: kind = .fish
        }
        print(Centipede.completionScript(for: kind))
    }
}
