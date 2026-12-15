import Darwin
import Foundation

/// What `install.sh --check` said about the feed's newest release (settings spec §7).
nonisolated enum UpdateCheck: Equatable, Sendable {
    /// It fits this Mac: its display version and its build (the feed's `sparkle:version`).
    case newest(version: String, build: Int)
    /// It needs a newer macOS than this Mac has: the script's refusal, as it says it.
    case doesNotFit(String)
    /// The feed could not be read, or the script did not run: the reason in `Couldn't check for updates: <reason>.`
    case failed(String)

    /// The reason when the script ended well without `<version> <build>`.
    static let unreadable = "the release information was unreadable"

    /// The script's answer from its exit status and output: 0 with `<version> <build>`, 1 with the refusal, 2 when the
    /// feed cannot be read; on a pipe its errors are one line starting with `Error: `. Any other end is a failure.
    static func read(status: Int32, out: String, err: String) -> UpdateCheck {
        let message = scriptMessage(err)
        switch status {
        case 0:
            let fields = out.split(whereSeparator: \.isWhitespace)
            guard fields.count == 2, let build = Int(fields[1]) else { return .failed(unreadable) }
            return .newest(version: String(fields[0]), build: build)
        case 1 where !message.isEmpty:
            return .doesNotFit(message)
        default:
            return .failed(message.isEmpty ? "the update script ended with status \(status)" : message)
        }
    }

    /// The script's last line on standard error, without its `Error: `.
    private static func scriptMessage(_ err: String) -> String {
        let line = err.split(whereSeparator: \.isNewline).last.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        let prefix = "Error: "
        return line.hasPrefix(prefix) ? String(line.dropFirst(prefix.count)) : line
    }
}

/// What `workdeck update` and `/update` make of a check (settings spec §5.6).
nonisolated enum UpdateDecision: Equatable, Sendable {
    /// Nothing newer than the installed version, named here.
    case upToDate(String)
    /// The installed version and the newer one.
    case offer(from: String, to: String)
    /// Why nothing can be installed, as the line says it.
    case refused(String)
}

/// Why `workdeck update` does nothing here, as the line says it.
nonisolated struct UpdateRefusal: Error, Equatable, Sendable {
    let message: String
}

/// The bundled `install.sh` (settings spec §7), behind a protocol: tests answer in memory and never run it.
@MainActor
protocol UpdateScriptRunning: Sendable {
    /// `install.sh --check`. It waits for the feed, so the view calls it off the main actor.
    nonisolated func check(_ script: URL) -> UpdateCheck
    /// Runs the install in this terminal, its output passed through; the script's exit status.
    func install(_ script: URL) -> Int32
}

/// The script run with `/bin/bash`, without the `WORKDECK_*` variables that point it at another feed or folder for
/// testing: an update always comes from Workdeck's feed into `/Applications`.
struct SystemUpdateScript: UpdateScriptRunning {
    nonisolated static let bash = "/bin/bash"
    /// How long the check may wait for the feed: the view waits for it, a Ctrl-C included.
    nonisolated static let checkSeconds = 30

    /// The process's environment variables (`CLIEnvironment.variables`).
    let variables: [String: String]

    nonisolated func check(_ script: URL) -> UpdateCheck {
        let process = Process()
        process.executableURL = URL(filePath: Self.bash)
        process.arguments = [script.path, "--check"]
        process.environment = Self.scriptEnvironment(variables)
        process.standardInput = FileHandle.nullDevice
        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        let ended = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in ended.signal() }
        do {
            try process.run()
        } catch {
            return .failed("bash couldn't be started")
        }
        // Read while it runs, so a long answer cannot fill a pipe and stall it.
        let out = CapturedText(output.fileHandleForReading)
        let err = CapturedText(errors.fileHandleForReading)
        guard ended.wait(timeout: .now() + .seconds(Self.checkSeconds)) == .success else {
            Self.stop(process, ended: ended)
            return .failed("the release information didn't arrive within \(Self.checkSeconds) seconds")
        }
        return .read(status: process.terminationStatus, out: out.text(), err: err.text())
    }

    func install(_ script: URL) -> Int32 {
        // In this terminal as `claude` runs here: Ctrl-C stops the script, not `workdeck` first.
        HereLauncher().run(Self.installArguments(script, variables: variables)) ?? 1
    }

    /// `/usr/bin/env` dropping each `WORKDECK_*` variable, then `/bin/bash` with the script and no arguments.
    nonisolated static func installArguments(_ script: URL, variables: [String: String]) -> [String] {
        ["/usr/bin/env"] + variables.keys.filter(isTestingVariable).sorted().flatMap { ["-u", $0] } + [bash, script.path]
    }

    /// `variables` without the `WORKDECK_*` ones.
    nonisolated static func scriptEnvironment(_ variables: [String: String]) -> [String: String] {
        variables.filter { !isTestingVariable($0.key) }
    }

    private nonisolated static func isTestingVariable(_ name: String) -> Bool {
        name.hasPrefix("WORKDECK_")
    }

    /// Ends the script and the `curl` it waits for: `Process` starts it in a process group of its own.
    private nonisolated static func stop(_ process: Process, ended: DispatchSemaphore) {
        let group = process.processIdentifier
        if kill(-group, SIGTERM) != 0 { process.terminate() }
        if ended.wait(timeout: .now() + 1) == .timedOut {
            kill(-group, SIGKILL)
        }
    }
}

/// A pipe's text, read to its end on another thread.
private nonisolated final class CapturedText: @unchecked Sendable {
    private let lock = NSLock()
    private let done = DispatchSemaphore(value: 0)
    private var data = Data()

    init(_ handle: FileHandle) {
        DispatchQueue.global().async {
            let read = handle.readDataToEndOfFile()
            self.lock.withLock { self.data = read }
            self.done.signal()
        }
    }

    /// What was read; what came within a second when something the script started still holds the pipe.
    func text() -> String {
        _ = done.wait(timeout: .now() + 1)
        return lock.withLock { String(decoding: data, as: UTF8.self) }
    }
}

/// `workdeck update` and `/update` (settings spec §5.6, §7): the feed's newest release, checked and installed by the
/// copy of the site's `install.sh` inside the app, as the site's command installs it.
nonisolated enum CLIUpdate {
    /// Where the script installs: the only copy it can update.
    static let applicationsCopy = URL(filePath: "/Applications/Workdeck.app")
    /// The question's text under its title.
    static let restartText = "Workdeck on this Mac restarts. Chats in Workdeck's tmux keep running, and Closed-Lid Mode stays as it is."
    static let choices = ["Update", "Cancel"]
    /// While the feed is read: the view's notice, and `workdeck update`'s first line.
    static let checking = "Checking for updates…"

    static func question(from: String, to: String) -> String {
        "Update Workdeck \(from) → \(to)?"
    }

    static func upToDate(_ version: String) -> String {
        "Workdeck \(version) is up to date."
    }

    /// `Couldn't check for updates: <reason>.`, one period at the end however the reason ends.
    static func couldNotCheck(_ reason: String) -> String {
        var reason = reason
        while reason.hasSuffix(".") { reason.removeLast() }
        return "Couldn't check for updates: \(reason)."
    }

    static func updating(from: String, to: String) -> String {
        "Updating Workdeck \(from) → \(to)…"
    }

    /// Home's line while the app remembers a newer version.
    static func available(_ version: String) -> String {
        "Workdeck \(version) is available · /update"
    }

    static func belongs(to path: String) -> String {
        "This workdeck belongs to \(path). Update the copy in /Applications, or build this one again."
    }

    /// A newer build is offered, otherwise the installed version is up to date (a `make install` build newer than the
    /// feed's included); a refusal is the script's sentence, a failure says the check failed. What came from the feed
    /// is shown without control characters.
    static func decide(_ check: UpdateCheck, installedVersion: String, installedBuild: Int) -> UpdateDecision {
        switch check {
        case .newest(let version, let build):
            build > installedBuild ? .offer(from: installedVersion, to: CLIText.sanitized(version)) : .upToDate(installedVersion)
        case .doesNotFit(let text):
            .refused(CLIText.sanitized(text))
        case .failed(let reason):
            .refused(couldNotCheck(CLIText.sanitized(reason)))
        }
    }

    /// The script inside `appBundle` when that is `/Applications/Workdeck.app` with symbolic links resolved, the copy
    /// the script replaces; otherwise where this `workdeck` belongs.
    static func script(in appBundle: URL?) -> Result<URL, UpdateRefusal> {
        guard let appBundle else { return .failure(UpdateRefusal(message: AppLinkError.appNotFound.message)) }
        let resolved = appBundle.resolvingSymlinksInPath()
        guard resolved.path == applicationsCopy.path else {
            return .failure(UpdateRefusal(message: belongs(to: CLIText.sanitized(resolved.path))))
        }
        return .success(applicationsCopy.appending(path: "Contents/Resources/install.sh"))
    }

    /// `workdeck update`: checks the feed, then installs a newer release with the script's own lines following
    /// `Updating Workdeck A → B…`. `streams` prints at once the dim `Checking for updates…` before the check, which can
    /// take seconds with nothing else on screen, and that line before the script's own. It asks nothing: typing it is
    /// the decision. 0 when up to date or installed, 1 otherwise.
    @MainActor
    static func run(_ environment: CLIEnvironment, runner: any UpdateScriptRunning,
                    streams: CLIStreams = .standard) -> (out: String, err: String, code: Int32) {
        let script: URL
        switch Self.script(in: environment.appBundle) {
        case .success(let url): script = url
        case .failure(let refusal): return ("", refusal.message + "\n", 1)
        }
        let mode = environment.isTerminal ? ColorMode.from(environment.variables) : .none
        streams.out(ANSI.encode(StyledLine(checking, .dim), mode: mode) + "\n")
        switch decide(runner.check(script), installedVersion: environment.appVersion, installedBuild: environment.appBuild) {
        case .upToDate(let version):
            return (upToDate(version) + "\n", "", 0)
        case .refused(let text):
            return ("", text + "\n", 1)
        case .offer(let from, let to):
            streams.out(updating(from: from, to: to) + "\n")
            return ("", "", runner.install(script) == 0 ? 0 : 1)
        }
    }
}
