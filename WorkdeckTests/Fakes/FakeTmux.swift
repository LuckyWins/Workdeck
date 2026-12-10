import Foundation
@testable import Workdeck

/// A tmux binary for tests: a script in a temporary folder that records each call's arguments and answers
/// `list-sessions` with `sessions` (exit 1, as with no server, while `nil`) and `new-session` with success unless
/// `failsNewSession`. It never starts anything.
final class FakeTmux {
    let folder = makeTemporaryDirectory()
    var binary: URL { folder.appending(path: "tmux") }
    private var log: URL { folder.appending(path: "calls") }

    /// The running sessions' names; `nil` when no server runs.
    var sessions: [String]? {
        didSet {
            let file = folder.appending(path: "sessions")
            if let sessions {
                try? Data(sessions.map { $0 + "\n" }.joined().utf8).write(to: file)
            } else {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    var failsNewSession = false {
        didSet {
            let file = folder.appending(path: "fails")
            if failsNewSession {
                FileManager.default.createFile(atPath: file.path, contents: Data())
            } else {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    /// Arguments end with \037 and calls with \036: the login shell's command has new lines of its own. Shell
    /// built-ins only, so a call is quick.
    private static let script = """
        #!/bin/sh
        folder=${0%/*}
        for argument in "$@"; do printf '%s\\037' "$argument"; done >> "$folder/calls"
        printf '\\036' >> "$folder/calls"
        case "$5" in
        list-sessions)
            [ -f "$folder/sessions" ] || exit 1
            while IFS= read -r name; do printf '%s\\n' "$name"; done < "$folder/sessions" ;;
        new-session) [ -f "$folder/fails" ] && exit 1 ;;
        esac
        exit 0

        """

    init() throws {
        try Self.script.write(to: binary, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
    }

    /// Each call's arguments as tmux got them (after `/usr/bin/env -u TMUX -u TMUX_TMPDIR <binary>`), in order.
    var calls: [[String]] {
        guard let text = try? String(contentsOf: log, encoding: .utf8) else { return [] }
        return text.split(separator: "\u{1E}", omittingEmptySubsequences: true).map { call in
            call.split(separator: "\u{1F}", omittingEmptySubsequences: false).dropLast().map(String.init)
        }
    }

    /// Each call's tmux command (`list-sessions`, `new-session`), after `-N -u -L workdeck`.
    var commands: [String] {
        calls.map { $0.count > 4 ? $0[4] : "" }
    }
}

/// What the tmux tests watch, in the order it happened. The fake tmux's calls are read from its log whenever
/// something else is recorded: each call has ended by then.
@MainActor
final class TmuxTimeline {
    let tmux: FakeTmux
    private var recorded: [String] = []
    private var pulled = 0

    init(tmux: FakeTmux) {
        self.tmux = tmux
    }

    func record(_ event: String) {
        pull()
        recorded.append(event)
    }

    var events: [String] {
        pull()
        return recorded
    }

    /// Writes into the timeline as `out …` and `err …`.
    var streams: CLIStreams {
        CLIStreams(out: { [self] in record("out " + $0) }, err: { [self] in record("err " + $0) })
    }

    private func pull() {
        let commands = tmux.commands
        recorded += commands.dropFirst(pulled).map { "tmux " + $0 }
        pulled = commands.count
    }
}

/// The app's link answering as told, recording `ensure-app` and each request in the timeline.
@MainActor
final class FakeAppLinking: AppLinking {
    let timeline: TmuxTimeline
    var ensured: Result<Void, AppLinkError> = .success(())
    var answer: Result<AppLinkResponse, AppLinkError> = .success(AppLinkResponse())

    init(timeline: TmuxTimeline) {
        self.timeline = timeline
    }

    func ensureApp() -> Result<Void, AppLinkError> {
        timeline.record("ensure-app")
        return ensured
    }

    func send(_ request: AppLinkRequest, timeout: Duration) -> Result<AppLinkResponse, AppLinkError> {
        timeline.record(request.rawValue)
        return answer
    }
}

/// Records the arguments and `launch` in the timeline instead of starting anything.
@MainActor
final class TimelineLauncher: ClaudeLaunching {
    let timeline: TmuxTimeline
    var launched: [[String]] = []
    var status: Int32? = 0

    init(timeline: TmuxTimeline) {
        self.timeline = timeline
    }

    func run(_ arguments: [String]) -> Int32? {
        launched.append(arguments)
        timeline.record("launch")
        return status
    }
}
