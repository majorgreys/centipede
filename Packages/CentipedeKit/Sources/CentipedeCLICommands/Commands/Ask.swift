import ArgumentParser
import CentipedeHub
import CentipedeHubClient
import Foundation

struct AskCmd: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "ask",
        abstract: "Ask ChatGPT for music in plain words; Centipede plays it.",
        discussion: """
            Prints ChatGPT’s reply and each step: ✓ ran, ✗ failed, • waiting,
            – dropped. When music is playing and the first pick would replace
            it, nothing runs until you say so: a terminal asks; otherwise pass
            --yes to play it or --queue to queue it after the current track.

            Exit codes: 0 done; 2 not run (declined, no terminal, or the plan
            expired); 69 the app isn’t running; 75 try again later (busy,
            timed out, network, plan limit); 78 sign in or check your plan in
            Settings → Ask; 1 anything else.
            """
    )

    @Argument(help: "What to play, e.g. 'queue something calmer'.")
    var text: [String]

    @Option(name: .customLong("zone-id"), help: "Zone id. Defaults to selected zone.")
    var zoneId: String?

    @Flag(name: .customLong("yes"), help: "Run a plan that would replace what’s playing, without asking.")
    var yes: Bool = false

    @Flag(name: .customLong("queue"), help: "Queue a plan that would replace what’s playing, without asking.")
    var queue: Bool = false

    @Flag(name: .customLong("json"), help: "Print the result as JSON (never prompts).")
    var json: Bool = false

    private var ask: String { text.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines) }

    func validate() throws {
        if yes && queue { throw ValidationError("--yes and --queue can’t be used together.") }
        if ask.isEmpty { throw ValidationError("Say what to play.") }
    }

    func run() async throws {
        let client = try hubClient()
        let result = try await client.ask(AskRequest(text: ask, zone: zoneId))
        show(result)
        guard result.status == .needsConfirmation, let pending = result.pending else {
            try finish(result)
            return
        }

        let choice: AskChoice
        if yes {
            choice = .run
        } else if queue {
            guard pending.canQueue else {
                warn("centipede: This plan can’t be queued instead.")
                throw ExitCode(2)
            }
            choice = .queue
        } else if !json && CLIRuntime.isInteractive() {
            choice = Self.prompt(canQueue: pending.canQueue)
        } else {
            warn("centipede: Not run. Pass --yes to play it, or --queue to queue it instead.")
            throw ExitCode(2)
        }

        let confirmed: AskResult
        do {
            confirmed = try await client.askConfirm(AskConfirmRequest(id: pending.id, choice: choice))
        } catch HubClientError.hub(let e) where e.code == .notFound {
            warn("centipede: \(e.message)")
            throw ExitCode(2)
        }
        if choice == .cancel {
            if let message = confirmed.message, !message.isEmpty, !json { emit(message) }
            throw ExitCode(2)
        }
        show(confirmed)
        try finish(confirmed)
    }

    /// Asks on the terminal: y runs, q queues instead (when the plan can),
    /// anything else (or end of input) cancels.
    static func prompt(canQueue: Bool) -> AskChoice {
        CLIRuntime.writeStdout("Play now? [y/N\(canQueue ? "/q = queue instead" : "")] ")
        let answer = CLIRuntime.readLine()?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch answer {
        case "y", "yes": return .run
        case "q" where canQueue: return .queue
        default: return .cancel
        }
    }

    /// The reply and the steps, as text; or the result as JSON.
    private func show(_ result: AskResult) {
        if json {
            // Only the final result is printed: a held plan is printed when
            // nothing follows it.
            if result.status != .needsConfirmation || !(yes || queue) { printJSON(result) }
            return
        }
        if let message = result.message, !message.isEmpty {
            emit(message)
        } else if result.status == .done && result.actions.isEmpty {
            emit(AskWording.noPick)
        }
        for action in result.actions { emit(Self.line(action)) }
    }

    static func line(_ action: AskAction) -> String {
        let detail = action.detail.flatMap { $0.isEmpty ? nil : $0 }
        switch action.state {
        case .ran: return "✓ \(action.line)" + (detail.map { " (\($0))" } ?? "")
        case .failed: return "✗ \(action.line)" + (detail.map { ": \($0)" } ?? "")
        case .unsure: return "? \(action.line)" + (detail.map { ": \($0)" } ?? "")
        case .pending: return "• \(action.line)"
        case .dropped: return "– \(action.line)"
        }
    }

    /// Warns for a failure and exits with the result's code.
    private func finish(_ result: AskResult) throws {
        switch result.status {
        case .busy: warn("centipede: \(AskWording.busy)")
        case .failed: warn("centipede: \(result.error.map(AskWording.text(for:)) ?? "The ask failed.")")
        default: break
        }
        let code = Self.exitCode(for: result)
        if code != 0 { throw ExitCode(code) }
    }

    static func exitCode(for result: AskResult) -> Int32 {
        switch result.status {
        case .done:
            // A pick that may still land (`unsure`) isn't a failure.
            let nothingRan = !result.actions.isEmpty
                && !result.actions.contains { $0.state == .ran || $0.state == .unsure }
            return nothingRan ? 1 : 0
        case .needsConfirmation: return 2
        case .busy: return 75
        case .failed:
            switch result.error {
            case .notSignedIn, .planUnavailable, .notEligible, .unsupported: return 78
            case .planLimit, .network, .timeout: return 75
            case .model, nil: return 1
            }
        }
    }
}
