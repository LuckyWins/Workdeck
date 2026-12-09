import Foundation
import Observation

/// State of the `workdeck` command's link for Settings → General.
@Observable
final class CommandLineToolController {
    private(set) var status: CommandLineToolLinkStatus
    /// True when the login shell's `PATH` lacks the link's folder.
    private(set) var pathHint = false
    private(set) var errorMessage: String?

    @ObservationIgnored private let link: CommandLineToolLink
    @ObservationIgnored private let runner: any ProcessRunning

    init(link: CommandLineToolLink, runner: any ProcessRunning = SystemProcessRunner()) {
        self.link = link
        self.runner = runner
        status = link.status()
    }

    var linkPath: String { link.linkURL.path }

    func refresh() async {
        status = link.status()
        pathHint = await probePathHint()
    }

    func install() async {
        do {
            try link.install()
            errorMessage = nil
        } catch {
            errorMessage = "Could not link the command: \(error.localizedDescription)"
        }
        await refresh()
    }

    /// Asks the login shell for its `PATH` off the main actor; no answer means no hint.
    private func probePathHint() async -> Bool {
        let runner = runner
        let folder = link.linkURL.deletingLastPathComponent().path
        let path = await Task.detached { Self.loginShellPath(runner: runner) }.value
        guard let path else { return false }
        return !path.split(separator: ":").contains { String($0) == folder }
    }

    nonisolated static func loginShellPath(runner: any ProcessRunning) -> String? {
        let result = runner.run(
            URL(filePath: "/bin/zsh"),
            arguments: ["-ilc", #"print -r -- "WORKDECK_PATH=$PATH""#],
            timeout: 5
        )
        guard !result.timedOut, let output = String(data: result.stdout, encoding: .utf8) else { return nil }
        // The last marker wins: a startup file that prints one earlier must not decide.
        guard let line = output.split(whereSeparator: \.isNewline).last(where: { $0.hasPrefix("WORKDECK_PATH=") }) else { return nil }
        return String(line.dropFirst("WORKDECK_PATH=".count))
    }
}
