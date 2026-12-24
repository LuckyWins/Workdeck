import CryptoKit
import Darwin
import Foundation
import SystemConfiguration

/// Everything `workdeck` reads from the Mac, gathered in one place so tests can point it at temporary folders.
struct CLIEnvironment {
    var home: URL
    /// The app's settings (`HelperConstants.appIdentifier`), read only.
    var appDefaults: UserDefaults
    var paths: WorkdeckPaths
    /// Claude Code's session event files, written by `workdeck-hook`.
    var sessionsDirectory: URL
    /// Codex's session event files, written by `workdeck-hook --agent codex`.
    var codexSessionsDirectory: URL
    /// Codex's own session files (`CodexSessionFiles.root`), where its limits are read.
    var codexRoot: URL
    var liveness: any ProcessLiveness
    var now: () -> Date
    /// Whether stdout is a terminal: chat titles are printed only then.
    var isTerminal: Bool
    /// Whether stderr is a terminal: a chat's title is part of a refusal only then.
    var isErrorTerminal: Bool
    /// The process's environment variables (`TERM`, `COLORTERM`, `NO_COLOR` pick the view's colors).
    var variables: [String: String]
    /// The Mac's name for the view's title, asked only when the view loads its data.
    var macName: () -> String
    /// Whether this is an SSH login (`SSH_CONNECTION` is set).
    var isSSH: Bool
    /// The `.app` that contains this executable, `nil` outside one.
    var appBundle: URL?
    /// Whether this user is the one logged in at the Mac's screen. `@Sendable`: the app link's client calls it on
    /// whatever thread it runs on.
    var consoleUserIsMe: @Sendable () -> Bool
    /// Starts the app in the background (`open -g`); whether `open` exited 0.
    var openApp: @Sendable (URL) -> Bool
    /// The same without Control Room, for another Mac (`AppLink.backgroundArgument`).
    var openAppInBackground: @Sendable (URL) -> Bool
    /// Whether the app runs, its socket or not.
    var appIsRunning: @Sendable (URL) -> Bool
    /// A process's parent (`sysctl`), so a live session whose `claude` is a child of a tmux pane's shell is found in
    /// Workdeck's tmux; `nil` when the process is gone. Tests answer in memory.
    var parentPID: @Sendable (Int32) -> Int32?
    /// The tmux binary (`WorkdeckTmux.binary`); `nil` when tmux is not installed.
    var tmux: URL?
    /// Runs the short tmux calls (`TmuxSessions.runProcess`); tests answer in memory.
    var tmuxCall: TmuxCall
    /// Whether a path is an executable file: where tmux and Homebrew are looked for. Tests answer in memory.
    var isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
    /// Between two looks for something that is about to happen (`ChatStartTurn`). Tests do not wait.
    var sleep: (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    /// This Mac's user, most often the one on another Mac too.
    var userName = NSUserName()
    /// `appBundle`'s version (`CFBundleShortVersionString`), what `workdeck update` names; empty outside an app.
    var appVersion = ""
    /// `appBundle`'s build (`CFBundleVersion`), what `workdeck update` compares with the feed's; 0 outside an app.
    var appBuild = 0

    /// The tmux binary now: the one found at start, else a new search, so a tmux installed while the view runs is seen
    /// without restarting it. The commands keep using `tmux`.
    func currentTmux() -> URL? {
        tmux ?? WorkdeckTmux.binary(path: variables["PATH"], isExecutable: isExecutable)
    }

    /// Homebrew's `brew`, where it installs: Apple silicon's folder first.
    func brew() -> URL? {
        ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"].first(where: isExecutable).map { URL(filePath: $0) }
    }

    static func standard() -> CLIEnvironment {
        let variables = ProcessInfo.processInfo.environment
        let home = homeFolder(variables: variables)
        let bundle = appBundle(ofExecutable: Bundle.main.executableURL)
        let info = appInfo(of: bundle)
        return CLIEnvironment(
            home: home,
            // `nil` only inside the app itself, whose standard defaults are that domain.
            appDefaults: UserDefaults(suiteName: HelperConstants.appIdentifier) ?? .standard,
            paths: paths(variables: variables, bundle: bundle),
            sessionsDirectory: SessionsDirectory.standard(),
            codexSessionsDirectory: SessionsDirectory.codex(),
            codexRoot: CodexSessionFiles.root(home: home),
            liveness: SystemProcessLiveness(),
            now: { Date() },
            isTerminal: isatty(STDOUT_FILENO) == 1,
            isErrorTerminal: isatty(STDERR_FILENO) == 1,
            variables: variables,
            macName: localMacName,
            isSSH: !(variables["SSH_CONNECTION"] ?? "").isEmpty,
            appBundle: bundle,
            consoleUserIsMe: consoleUserIsMe,
            openApp: { openApp($0) },
            openAppInBackground: { openApp($0, arguments: [AppLink.backgroundArgument]) },
            appIsRunning: isRunning,
            parentPID: CodexProcess.parentPID,
            tmux: WorkdeckTmux.binary(path: variables["PATH"], isExecutable: { FileManager.default.isExecutableFile(atPath: $0) }),
            tmuxCall: TmuxSessions.runProcess,
            appVersion: info.version,
            appBuild: info.build
        )
    }

    /// The version and build in `bundle`'s `Info.plist` (the app that holds `Contents/Helpers/workdeck`); empty and 0
    /// when it cannot be read.
    nonisolated static func appInfo(of bundle: URL?) -> (version: String, build: Int) {
        guard let bundle, let data = try? Data(contentsOf: bundle.appending(path: "Contents/Info.plist")),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            return ("", 0)
        }
        return (plist["CFBundleShortVersionString"] as? String ?? "", Int(plist["CFBundleVersion"] as? String ?? "") ?? 0)
    }

    /// The home folder: `WORKDECK_CLI_HOME` when set to an absolute path (a testing aid, see docs/testing.md), else the
    /// user's. `FileManager` ignores `HOME`, so the manual checks need this to keep real chats out of reach.
    nonisolated static func homeFolder(variables: [String: String]) -> URL {
        if let path = variables["WORKDECK_CLI_HOME"], path.hasPrefix("/") {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
    }

    /// Workdeck's support folder, with the app's socket: in `WORKDECK_CLI_HOME` too, but not for the installed app. `sshd` runs
    /// that one's command for other Macs, and one that is set up to take any variable from them must not let them pick the
    /// socket.
    nonisolated static func paths(variables: [String: String], bundle: URL?) -> WorkdeckPaths {
        guard let home = testHome(variables: variables, bundle: bundle) else { return .standard() }
        return WorkdeckPaths(supportDirectory: home.appending(path: "Library/Application Support/Workdeck"))
    }

    /// Workdeck's tmux goes the same way: what a test attaches to must never be the user's own server. The whole path counts, as
    /// two homes may end alike.
    nonisolated static func tmuxSocketName(variables: [String: String], bundle: URL?) -> String {
        guard let home = testHome(variables: variables, bundle: bundle) else { return "workdeck" }
        return "workdeck-test-" + SHA256.hash(data: Data(home.path.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
    }

    /// `WORKDECK_CLI_HOME`, which the installed app and its command never take.
    private nonisolated static func testHome(variables: [String: String], bundle: URL?) -> URL? {
        guard variables["WORKDECK_CLI_HOME"]?.hasPrefix("/") == true, bundle?.path != CLIUpdate.applicationsCopy.path else { return nil }
        return homeFolder(variables: variables)
    }

    /// The Mac's local host name ("mac-mini", as Bonjour announces it), read from the system's configuration without
    /// asking a resolver, so it never waits on DNS; the kernel's host name otherwise.
    nonisolated static func localMacName() -> String {
        if let name = SCDynamicStoreCopyLocalHostName(nil) as String?, !name.isEmpty {
            return macName(fromHostName: name)
        }
        var buffer = [CChar](repeating: 0, count: Int(MAXHOSTNAMELEN) + 1)
        guard gethostname(&buffer, buffer.count - 1) == 0 else { return "" }
        return macName(fromHostName: buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) })
    }

    /// The name before the first dot: "mac-mini.local" and "mac-mini.example.com" → "mac-mini".
    nonisolated static func macName(fromHostName hostName: String) -> String {
        String(hostName.prefix { $0 != "." })
    }

    /// The first ancestor folder ending in `.app` of the executable's path with symlinks resolved
    /// (`~/.local/bin/workdeck` links into `Workdeck.app/Contents/Helpers/`).
    nonisolated static func appBundle(ofExecutable executable: URL?) -> URL? {
        guard var url = executable?.resolvingSymlinksInPath() else { return nil }
        while url.path != "/" {
            url = url.deletingLastPathComponent()
            if url.pathExtension == "app" { return url }
        }
        return nil
    }

    nonisolated static func consoleUserIsMe() -> Bool {
        var uid: uid_t = 0
        var gid: gid_t = 0
        guard SCDynamicStoreCopyConsoleUser(nil, &uid, &gid) != nil else { return false }
        return uid == getuid()
    }

    /// Whether a process of this user runs the app's own program, which this command is not.
    nonisolated static func isRunning(_ bundle: URL) -> Bool {
        let program = bundle.appending(path: "Contents/MacOS/Workdeck")
        guard let path = try? program.resourceValues(forKeys: [.canonicalPathKey]).canonicalPath else { return false }
        return UserProcesses.all().contains { UserProcesses.file(of: $0) == path }
    }

    /// `open -g` for the app, with a clean environment as the installer's `clean_env`: HOME, USER, LOGNAME and the system
    /// PATH. An app opened from a shell gets that shell's variables (an SSH session's, an agent's), and Workdeck hands
    /// its environment on to the chats in its tmux; launchd adds the login session's own for any app.
    /// `arguments` reach only an app that starts, not one that runs.
    nonisolated static func openProcess(_ bundle: URL, arguments: [String] = [], home: String, user: String) -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = ["-g", bundle.path(percentEncoded: false)] + (arguments.isEmpty ? [] : ["--args"] + arguments)
        process.environment = ["HOME": home, "USER": user, "LOGNAME": user, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        return process
    }

    nonisolated static func openApp(_ bundle: URL, arguments: [String] = []) -> Bool {
        let process = openProcess(bundle, arguments: arguments, home: ProcessInfo.processInfo.environment["HOME"] ?? NSHomeDirectory(),
                                  user: NSUserName())
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        do {
            try process.run()
        } catch {
            return false
        }
        // `open` that hangs is killed after 10 s.
        if finished.wait(timeout: .now() + 10) == .timedOut {
            process.terminate()
            return false
        }
        return process.terminationStatus == 0
    }
}
