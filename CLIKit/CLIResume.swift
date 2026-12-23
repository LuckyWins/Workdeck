import Foundation

/// `workdeck resume ID`, `workdeck new FOLDER` and `workdeck attach [--session] ID`: continue or start a chat in
/// Workdeck's tmux and attach to it, or with `--here` (or without tmux) run `claude` in this terminal. The links,
/// checks and the command come from `ChatLaunch`, as in the interactive view; the exit code is the tmux client's (0
/// after a detach) or `claude`'s. While the app or the chat's session starts, stderr says so.
enum CLIResume {
    /// Printed on stderr before `claude` runs here over SSH (spec §5.5).
    nonisolated static let sshWarning = "Over SSH, Claude Code can't reach its login unless you run security unlock-keychain first."

    static func resume(id: String, account: String?, force: Bool, here: Bool = false, environment: CLIEnvironment,
                       launcher: ClaudeLaunching, appLink: (any AppLinking)? = nil,
                       streams: CLIStreams = .standard) async -> CLIResult {
        if let refused = refusalWithoutTmux(here: here, environment: environment) { return refused }
        let store = ClaudeInstanceStore(defaults: environment.appDefaults, home: environment.home)
        let instances = store.instances
        if let account, let unknown = CLIResult.unknownAccount(account, in: instances) { return unknown }
        if let account, let off = CLIResult.accountOff(account, in: store) { return off }
        let tmux = here ? nil : tmuxRunner(environment, launcher: launcher, appLink: appLink, streams: streams)
        // A chat with a live session in Workdeck's tmux is attached to, even while it is open elsewhere too: starting
        // it again would write to it from one more place. Asked before the chats are read, so a new chat that has no
        // transcript yet is found too.
        // (A live session of an account that is off is still attached to: live sessions still show.)
        if let tmux, let name = sessionName(running: id, tmux: tmux, environment: environment) {
            return finished(tmux.attach(name: name))
        }
        let links = ChatLinkStore(defaults: environment.appDefaults)
        let chats = await ChatIndex().scan(instances, links: links.links)
        guard let chat = chats.first(where: { $0.id == id }) else { return refusal("No chat with ID \"\(id)\".") }
        let data = accounts(instances, store: store, environment: environment)
        // A chat that only accounts that are off hold is not one the Chats window lists: without `--as` it fails, named by
        // its owner. With `--as` an account that is on it continues there: that is how such a chat is continued, now that
        // the Chats window no longer lists it.
        if account == nil, !ChatAccounts.isListed(owner: chat.owner, linkedInto: chat.linkedInto, enabled: data.enabledInstances) {
            return .turnedOff(chat.owner)
        }
        let targetName = account.map(CLIResult.accountName) ?? ContinueFlow.defaultTarget(for: chat, data: data)
        guard let target = instances.first(where: { $0.name == targetName }) else { return .noAccount(targetName, in: instances) }
        guard let owner = instances.first(where: { $0.name == chat.owner }) else { return .noAccount(chat.owner, in: instances) }
        // A title is display-only: shown on a terminal, never in piped output.
        let shownName = environment.isErrorTerminal ? CLIChats.displayTitle(chat) : chat.id
        let turn = await ChatStartTurn.take(chat.id, in: environment, waits: !force) {
            if environment.isErrorTerminal { streams.err(ChatStartTurn.waiting + "\n") }
        }
        var lock: ChatStartLock?
        switch turn {
        case .ours(let taken): lock = taken
        case .opened: break
        case .stillStarting where force: break
        case .stillStarting:
            return refusal("\"\(shownName)\" is still being opened in Workdeck. Try again in a moment, or use --force to continue anyway.")
        }
        defer { lock?.release() }
        // Read again: the chats' scan and the wait above may have taken a while, and the chat may have been opened meanwhile.
        if !force, let tmux, let name = sessionName(running: chat.id, tmux: tmux, environment: environment) {
            lock?.release()
            return finished(tmux.attach(name: name))
        }
        if !force, let session = CLISessions.open(in: environment).first(where: { $0.id == chat.id }) {
            return refusal("\"\(shownName)\" is open in \(CLIText.sanitized(session.hostName)) on this Mac. Writing to it from two places corrupts it. Use --force to continue anyway.")
        }
        if let tmux {
            let opened = tmux.openChat(chat, target: target, owner: owner, linkStore: links)
            // Control Room finds the chat's session in tmux from here on.
            lock?.release()
            switch opened {
            case .success(let name): return finished(tmux.attach(name: name))
            case .failure(let error): return refusal(error.message)
            }
        }
        switch ChatLaunch.prepare(chat: chat, target: target, owner: owner, linkStore: links) {
        case .success(let arguments):
            lock?.release(after: ChatStartTurn.hereLimit)
            return launchedHere(arguments, environment: environment, launcher: launcher, streams: streams)
        case .failure(let error): return refusal(error.message)
        }
    }

    /// The session of Workdeck's tmux in which a live session of the chat `id` runs. Matched by the pane's process, not the
    /// name, which `/clear` leaves on another conversation; tmux is listed only when a live session has the ID.
    private static func sessionName(running id: String, tmux: TmuxRunner, environment: CLIEnvironment) -> String? {
        let live = CLISessions.open(in: environment)
        guard live.contains(where: { $0.id == id && $0.pid != nil }), let listed = tmux.sessions() else { return nil }
        return WorkdeckTmux.sessionName(runningChat: id, live: live, parent: environment.parentPID, in: listed)
    }

    static func new(folder: String, account: String?, here: Bool = false, environment: CLIEnvironment,
                    launcher: ClaudeLaunching, appLink: (any AppLinking)? = nil,
                    streams: CLIStreams = .standard) async -> CLIResult {
        if let refused = refusalWithoutTmux(here: here, environment: environment) { return refused }
        let store = ClaudeInstanceStore(defaults: environment.appDefaults, home: environment.home)
        let instances = store.instances
        if let account, let unknown = CLIResult.unknownAccount(account, in: instances) { return unknown }
        if let account, let off = CLIResult.accountOff(account, in: store) { return off }
        let url = resolved(folder, home: environment.home)
        let targetName: String
        if let account {
            targetName = CLIResult.accountName(account)
        } else {
            let links = ChatLinkStore(defaults: environment.appDefaults).links
            targetName = await defaultAccount(for: url, data: accounts(instances, store: store, environment: environment), links: links)
        }
        guard let target = instances.first(where: { $0.name == targetName }) else { return .noAccount(targetName, in: instances) }
        if !here, let tmux = tmuxRunner(environment, launcher: launcher, appLink: appLink, streams: streams) {
            // The chat's ID up front: it names the tmux session before `claude` has written anything.
            let id = UUID().uuidString.lowercased()
            switch tmux.openNewChat(id: id, in: url, target: target) {
            case .success(let name): return finished(tmux.attach(name: name))
            case .failure(.launch(.folderMissing)): return refusal("No folder at \"\(folder)\".")
            case .failure(let error): return refusal(error.message)
            }
        }
        switch ChatLaunch.newChat(folder: url, target: target) {
        case .success(let arguments): return launchedHere(arguments, environment: environment, launcher: launcher, streams: streams)
        case .failure: return refusal("No folder at \"\(folder)\".")
        }
    }

    /// Over SSH without tmux and without `--here`, 1 with the way out (spec §5.5); at the Mac, `claude` runs here.
    nonisolated static let sshWithoutTmux = "tmux is not installed. Over SSH a chat needs Workdeck's tmux to reach Claude Code's login: brew install tmux, or pass --here after security unlock-keychain."

    private static func refusalWithoutTmux(here: Bool, environment: CLIEnvironment) -> CLIResult? {
        guard !here, environment.isSSH, environment.tmux == nil else { return nil }
        return refusal(sshWithoutTmux)
    }

    /// `workdeck attach ID`: the chat with this ID running in Workdeck's tmux, or the session of that name, in this
    /// terminal.
    static func attach(id: String, environment: CLIEnvironment, launcher: ClaudeLaunching,
                       appLink: (any AppLinking)? = nil, streams: CLIStreams = .standard) -> CLIResult {
        guard let tmux = tmuxRunner(environment, launcher: launcher, appLink: appLink, streams: streams) else {
            return refusal(TmuxRunner.notInstalled)
        }
        switch tmux.session(for: id, live: CLISessions.open(in: environment), parentPID: environment.parentPID) {
        case .success(let name): return finished(tmux.attach(name: name))
        case .failure(let error): return refusal(error.message)
        }
    }

    /// `workdeck attach --session NAME`: the session of Workdeck's tmux with exactly this name, in this terminal. No
    /// chat is looked for: the app's Terminal window attaches to the session it has just started, while the chat it
    /// continues may still be live outside tmux (Continue Anyway) and `attach ID` would refuse it.
    static func attach(session name: String, environment: CLIEnvironment, launcher: ClaudeLaunching,
                       appLink: (any AppLinking)? = nil, streams: CLIStreams = .standard) -> CLIResult {
        guard let tmux = tmuxRunner(environment, launcher: launcher, appLink: appLink, streams: streams) else {
            return refusal(TmuxRunner.notInstalled)
        }
        if case .failure(let error) = tmux.checkSession(name) { return refusal(error.message) }
        return finished(tmux.attach(name: name))
    }

    /// A runner for Workdeck's tmux whose detach line goes to stdout at once; `nil` without tmux. The app starting is
    /// said on stderr always, the chat's session starting only on a terminal.
    private static func tmuxRunner(_ environment: CLIEnvironment, launcher: ClaudeLaunching, appLink: (any AppLinking)?,
                                   streams: CLIStreams) -> TmuxRunner? {
        guard let tmux = environment.tmux else { return nil }
        let isErrorTerminal = environment.isErrorTerminal
        return TmuxRunner(tmux: tmux, client: appLink ?? AppLinkClient.standard(environment), launcher: launcher,
                          size: SystemTerminal().size, call: environment.tmuxCall, onWait: { wait in
            switch wait {
            case .app: streams.err(TmuxRunner.startingApp + "\n")
            case .chat: if isErrorTerminal { streams.err(TmuxRunner.startingChat + "\n") }
            }
        }) { line in
            streams.out(line + "\n")
        }
    }

    /// The tmux client's exit code, or 1 with the message when the chat could not be run or attached.
    private static func finished(_ result: Result<Int32, TmuxRunError>) -> CLIResult {
        switch result {
        case .success(let code): CLIResult(out: "", err: "", code: code)
        case .failure(let error): refusal(error.message)
        }
    }

    /// The instances and each project's Default Account, as the view reads them (no Mac name: nothing is drawn).
    private static func accounts(_ instances: [ClaudeInstance], store: ClaudeInstanceStore,
                                 environment: CLIEnvironment) -> InteractiveData {
        InteractiveData(macName: "", home: environment.home, instances: instances, off: InteractiveData.off(in: store),
                        defaultAccounts: ChatDefaultAccounts.all(in: environment.appDefaults))
    }

    /// The Default Account of the project whose newest chat ran in `folder` while it is on, else the first account on.
    private static func defaultAccount(for folder: URL, data: InteractiveData, links: Set<String>) async -> String {
        let chats = await ChatIndex().scan(data.instances, links: links)
        return data.defaultAccount(forProject: ChatDefaultAccounts.projectDirectoryName(of: folder, in: chats))
            ?? data.enabledInstances.first?.name ?? ClaudeInstance.mainName
    }

    /// `~` and relative paths, as the shell would have read them.
    private static func resolved(_ folder: String, home: URL) -> URL {
        if folder == "~" { return home }
        if folder.hasPrefix("~/") { return home.appending(path: String(folder.dropFirst(2))).standardizedFileURL }
        return URL(filePath: folder).standardizedFileURL
    }

    /// `claude`'s exit code, or 1 with the message when the login shell could not be started. Over SSH the warning
    /// comes first, on stderr at once.
    private static func launchedHere(_ arguments: [String], environment: CLIEnvironment, launcher: ClaudeLaunching,
                                     streams: CLIStreams) -> CLIResult {
        if environment.isSSH { streams.err(sshWarning + "\n") }
        guard let code = launcher.run(arguments) else { return refusal(ChatLaunchError.shellNotStarted.message) }
        return CLIResult(out: "", err: "", code: code)
    }

    private static func refusal(_ message: String) -> CLIResult {
        CLIResult(out: "", err: message + "\n", code: 1)
    }
}
