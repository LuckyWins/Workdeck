import Foundation

/// Does what the view's model asks beyond drawing: runs `claude` in this terminal or in Workdeck's tmux, attaches to
/// a chat there, links and unlinks chats, asks the app to change settings and accounts, and reloads the data
/// afterwards. Every launch clears `isLaunching`, a refused one too; a refusal is the view's message line and stays on
/// its screen, while Home comes back once the chat has run or been detached from (spec §5.5), and `/settings` once a
/// sign-in has (settings spec §5.4).
final class EffectRunner {
    private let environment: CLIEnvironment
    private let terminal: TerminalDevice
    private let launcher: ClaudeLaunching
    private let linkStore: ChatLinkStore
    private let dataSource: InteractiveDataSource
    let appLink: any AppLinking
    private let updates: any UpdateScriptRunning
    /// Draws a line in the view while an effect waits, over the notice drawn before it (the loop sets it); the
    /// effect's own state replaces it when the effect ends.
    var showWhileWaiting: @MainActor @Sendable (StyledLine) -> Void = { _ in }

    init(environment: CLIEnvironment, terminal: TerminalDevice, launcher: ClaudeLaunching, linkStore: ChatLinkStore,
         dataSource: InteractiveDataSource = InteractiveDataSource(), appLink: (any AppLinking)? = nil,
         updates: (any UpdateScriptRunning)? = nil) {
        self.environment = environment
        self.terminal = terminal
        self.launcher = launcher
        self.linkStore = linkStore
        self.dataSource = dataSource
        self.appLink = appLink ?? AppLinkClient.standard(environment)
        self.updates = updates ?? SystemUpdateScript(variables: environment.variables)
    }

    /// What the loop does after an effect.
    nonisolated struct Outcome: Equatable {
        /// `false` when the terminal could not be put back in raw mode after the chat, so the view cannot go on.
        var keepsTerminal = true
        /// A launch in tmux was refused after the view waited for it: the keys typed meanwhile, read or not, go.
        var dropsTypeAhead = false
        /// A Ctrl-C was among the keys dropped after a wait: the view quits, as Ctrl-C does anywhere (a chat already
        /// started in tmux keeps running there, unattached).
        var quits = false
        /// A sign-in's `claude` has run: the view is back on `/settings`, which asks the app again (`.loadSettings`),
        /// in the background as on opening.
        var reloadsSettings = false
        /// The account just added, not signed in: the loop signs in to it next (`.signIn`), as an effect of its own,
        /// once the keys typed while the app added it are dropped; a Ctrl-C among them, read by the loop meanwhile or
        /// still waiting in the terminal, quits instead.
        var signsIn: String?
        /// `/update` was confirmed: the view ends, and `CLIRunner` installs in the terminal it gives back. The view
        /// does not come back, since its own code is replaced (settings spec §5.6).
        var installsUpdate = false
    }

    /// Runs `effect`, then reloads the data.
    @discardableResult
    func perform(_ effect: InteractiveEffect, state: inout InteractiveState, renderer: inout FrameRenderer) async -> Outcome {
        var keepsTerminal = true
        var ranClaude = false
        var refused = false
        var interrupted = false
        var signedIn = false
        /// The view waited for the app to change the accounts: the keys typed meanwhile were meant for the old screen.
        var waited = false
        var signsIn: String?
        effects: switch effect {
        case .quit:
            return Outcome()
        case .continueChat(let chat, let account, let here):
            state.isLaunching = false
            guard let owner = instance(chat.owner, &state), let target = instance(account, &state) else { break }
            let lock: ChatStartLock?
            switch await ChatStartTurn.take(chat.id, in: environment, onWait: { [showWhileWaiting] in
                showWhileWaiting(StyledLine(ChatStartTurn.waiting, .dim))
            }) {
            case .ours(let taken): lock = taken
            case .opened:
                // Workdeck has it open by now: this terminal goes to it, or the message says where it is.
                guard let runner = tmuxRunner(&state) else { break effects }
                let running = runner.session(for: chat.id, live: CLISessions.open(in: environment), parentPID: environment.parentPID)
                (keepsTerminal, ranClaude, refused, interrupted) = attachInTmux(running, runner: runner, state: &state, renderer: &renderer)
                break effects
            case .stillStarting:
                state.message = StyledLine(ChatStartTurn.stillStarting, .error)
                refused = true
                break effects
            }
            defer { lock?.release() }
            if here {
                switch ChatLaunch.prepare(chat: chat, target: target, owner: owner, linkStore: linkStore) {
                case .success(let arguments):
                    lock?.release(after: ChatStartTurn.hereLimit)
                    keepsTerminal = runHere(arguments, state: &state, renderer: &renderer)
                    ranClaude = true
                case .failure(let error): state.message = StyledLine(error.message, .error)
                }
                break
            }
            guard let runner = tmuxRunner(&state) else { break }
            let opened = runner.openChat(chat, target: target, owner: owner, linkStore: linkStore)
            // Control Room finds the chat's session in tmux from here on.
            lock?.release()
            (keepsTerminal, ranClaude, refused, interrupted) = attachInTmux(opened, runner: runner, state: &state, renderer: &renderer)
        case .newChat(let folder, let account, let here):
            state.isLaunching = false
            guard let target = instance(account, &state) else { break }
            if here {
                switch ChatLaunch.newChat(folder: folder, target: target) {
                case .success(let arguments):
                    keepsTerminal = runHere(arguments, state: &state, renderer: &renderer)
                    ranClaude = true
                case .failure(let error): state.message = StyledLine(error.message, .error)
                }
                break
            }
            guard let runner = tmuxRunner(&state) else { break }
            // The chat's ID up front: it names the tmux session before `claude` has written anything.
            let id = UUID().uuidString.lowercased()
            (keepsTerminal, ranClaude, refused, interrupted) = attachInTmux(
                runner.openNewChat(id: id, in: folder, target: target), runner: runner, state: &state, renderer: &renderer)
        case .attach(let name):
            state.isLaunching = false
            guard let runner = tmuxRunner(&state) else { break }
            (keepsTerminal, ranClaude, refused, interrupted) = attachInTmux(
                runner.checkSession(name).map { name }, runner: runner, state: &state, renderer: &renderer)
        case .installTmux:
            state.isLaunching = false
            keepsTerminal = installTmux(state: &state, renderer: &renderer)
        case .loadLid:
            // The app is only read: nothing else is reloaded.
            state.data.lid = await appLink.lidStatus()
            return Outcome()
        case .setLid(let on):
            let result = await appLink.setLid(on)
            state.data.lid = result.view
            // A failure's text, else why the state is not the one asked for (a safeguard refused it).
            state.message = (result.error ?? result.view.refusal(ofRequest: on)).map { StyledLine($0, .error) }
            // Keys typed during the wait were meant for the old state: replayed, a ⏎ would flip the mode back.
            let typedControlC = terminal.flushInput()
            return Outcome(dropsTypeAhead: true, quits: typedControlC)
        case .loadSettings:
            // The app is only read: nothing else is reloaded.
            state.data.settings = await appLink.settingsReport()
            return Outcome()
        case .setSetting(let setting, let value):
            let (settings, refusal) = await appLink.set(setting, to: value, starting: startingApp)
            state.data.settings = settings
            state.settingsNote = refusal.map { SettingsNote(row: SettingsRow(setting), text: $0) }
            // The notice drawn while it waited goes.
            state.message = nil
            // As for the lid: keys typed during the wait were meant for the old state, and a ⏎ would flip it back.
            let typedControlC = terminal.flushInput()
            return Outcome(dropsTypeAhead: true, quits: typedControlC)
        case .review(let kind, let action):
            finishReview(await appLink.review(kind, action, starting: startingApp), kind: kind, replacing: false, state: &state)
            return flushedAfterWaiting()
        case .applyReview(let review):
            finishReview(await appLink.apply(review), kind: review.kind, replacing: true, state: &state)
            return flushedAfterWaiting()
        case .addAccount(let name):
            state.isLaunching = false
            let change = await appLink.addAccount(name, starting: startingApp)
            state.data.settings = change.settings
            // The notice drawn while it waited goes.
            state.message = nil
            waited = true
            if let refusal = change.refusal {
                // The box stays, so the name can be changed.
                state.message = StyledLine(refusal, .error)
                break
            }
            if case .addAccount = state.screen { InteractiveModel.pop(&state) }
            InteractiveModel.selectSettingsRow(.account(name), &state)
            // The app opens no Terminal: the view signs in next, unless the folder is signed in already. Not here: the
            // keys the loop read while the app answered must be dropped first, a Ctrl-C among them quitting. Its alias
            // note is in the report, under the account.
            if let account = change.settings.report?.accounts.first(where: { $0.name == name }),
               !AccountScreens.isSignedIn(account) {
                signsIn = name
            }
        case .signIn(let name):
            state.isLaunching = false
            state.message = nil
            (keepsTerminal, signedIn, refused, interrupted) = signIn(name, state: &state, renderer: &renderer)
        case .removeAccount(let name):
            let change = await appLink.removeAccount(name, starting: startingApp)
            state.data.settings = change.settings
            state.message = nil
            waited = true
            if let refusal = change.refusal {
                state.settingsNote = SettingsNote(row: .account(name), text: refusal)
            } else if let line = change.note {
                // The account's row is gone: the window's text and the line go under `+ Add account…`.
                state.settingsNote = SettingsNote(row: .addAccount, text: InstanceText.aliasLeftBehind, detail: line)
            } else {
                state.settingsNote = nil
            }
        case .setAccountPower(let name, let on):
            let change = await appLink.setAccountPower(name, on: on, starting: startingApp)
            state.data.settings = change.settings
            state.message = nil
            waited = true
            // A refusal is the note under the account's row, as for Remove.
            state.settingsNote = change.refusal.map { SettingsNote(row: .account(name), text: $0) }
        case .setDefaultAccount(let project, let account):
            state.message = await appLink.setDefaultAccount(project: project, account: account, starting: startingApp)
                .map { StyledLine($0, .error) }
            waited = true
        case .checkUpdate:
            InteractiveModel.showUpdate(await updateDecision(), &state)
            // Keys typed while the feed was read were meant for the old screen: replayed, a ⏎ would answer the question.
            return flushedAfterWaiting()
        case .installUpdate:
            return Outcome(installsUpdate: true)
        case .loadMacs:
            // Asked by the loop in the background; the app is only read.
            state.data.macs = await macsLoad(isLooking: state.screen == .addMac, starting: startingApp)
            return Outcome()
        case .inviteMac:
            await performMacs(.macInvite, state: &state)
            return flushedAfterWaiting()
        case .cancelMacInvitation:
            await performMacs(.macInviteCancel, state: &state)
            return flushedAfterWaiting()
        case .addMac(let mac):
            await addMac(mac, state: &state)
            return flushedAfterWaiting()
        case .tryMac(let id):
            await performMacs(.macTry, MacCall(id: id), state: &state)
            return flushedAfterWaiting()
        case .removeMac(let id, let wasConnected):
            await removeMac(id, wasConnected: wasConnected, state: &state)
            return flushedAfterWaiting()
        case .link(let chat, let account):
            guard let owner = instance(chat.owner, &state), let target = instance(account, &state) else { break }
            do {
                try ChatLaunch.link(chat, from: owner, into: target, linkStore: linkStore)
            } catch {
                state.message = StyledLine(error.message, .error)
            }
        case .unlink(let chat, let account):
            guard let owner = instance(chat.owner, &state), let target = instance(account, &state) else { break }
            ChatLaunch.unlink(chat, from: owner, in: target, linkStore: linkStore)
        case .endChat(let question):
            state.message = nil
            await endChat(question, state: &state)
            waited = true
        }
        // Quitting: nothing to reload.
        if interrupted { return Outcome(keepsTerminal: keepsTerminal, quits: true) }
        state.now = environment.now()
        // The window may have changed size while the chat ran: scrolling screens stop at their last row for this one.
        state.viewHeight = terminal.size.rows
        state.viewWidth = terminal.size.columns
        // The tmux sessions are listed by the loop, which lists them again once the effect is over.
        var loaded = await dataSource.load(environment)
        loaded.tmuxSessions = state.data.tmuxSessions
        loaded.lid = state.data.lid
        loaded.settings = state.data.settings
        loaded.macs = state.data.macs
        InteractiveModel.replaceData(loaded, &state)
        if ranClaude {
            InteractiveModel.returnHome(&state)
        } else if signedIn {
            InteractiveModel.returnToSettings(&state)
        }
        // Keys typed while the view waited for the app or tmux were meant for the chat, a second ⏎ among them: none
        // reaches the view, but a Ctrl-C still quits it. Flushed after the reload, so what arrived meanwhile goes too.
        let dropsTypeAhead = refused || waited
        let interruptedMeanwhile = dropsTypeAhead && terminal.flushInput()
        return Outcome(keepsTerminal: keepsTerminal, dropsTypeAhead: dropsTypeAhead, quits: interruptedMeanwhile,
                       reloadsSettings: signedIn, signsIn: interruptedMeanwhile ? nil : signsIn)
    }

    /// Ends the chat as `workdeck end --yes` does. The listing the view has loses the session at once.
    private func endChat(_ question: ChatEndQuestion, state: inout InteractiveState) async {
        let lock: ChatStartLock
        switch ChatStartLocks(supportDirectory: environment.paths.supportDirectory).take(question.end.chat) {
        case .taken(let taken): lock = taken
        case .busy: return state.message = StyledLine(ChatEnd.isStarting, .error)
        case .unavailable: return state.message = StyledLine(ChatEnd.failed, .error)
        }
        defer { lock.release() }
        guard let runner = tmuxRunner(&state) else { return }
        switch await runner.end(question.end, live: { CLISessions.open(in: environment) }, parentPID: environment.parentPID) {
        case .ended(let session): state.data.tmuxSessions.removeAll { $0.name == session }
        case .hadEnded: break
        case .askAgain(let end): InteractiveModel.askToEnd(ChatEndQuestion(chat: question.chat, end: end), &state)
        case .notEnded(let message): state.message = StyledLine(message, .error)
        }
    }

    /// Runs `claude` for the extra account `name` so the user can log in (settings spec §5.4), as the window's sign-in
    /// script does: in a new session of Workdeck's tmux when tmux is installed, over SSH too, since its server runs in
    /// the Mac's login session; here at the Mac without tmux; never over SSH without tmux, where a login can't be
    /// saved to the Keychain. Returns as `attachInTmux` does, `ran` once `claude` has run.
    private func signIn(_ name: String, state: inout InteractiveState,
                        renderer: inout FrameRenderer) -> (keepsTerminal: Bool, ran: Bool, refused: Bool, interrupted: Bool) {
        // The app's name, checked as the window checks a new one before it becomes part of a path.
        guard InstanceNameError.check(name, existing: []) == nil else {
            state.message = StyledLine("No account named \"\(CLIText.sanitized(name))\".", .error)
            return (true, false, false, false)
        }
        let account = ClaudeInstance.extra(named: name, home: environment.home)
        if environment.currentTmux() != nil, let runner = tmuxRunner(&state) {
            return attachInTmux(runner.openSignIn(account, home: environment.home), runner: runner, isSignIn: true,
                                state: &state, renderer: &renderer)
        }
        if environment.isSSH {
            state.message = AccountScreens.sshRefusalMessage
            return (true, false, false, false)
        }
        guard let command = ShellCommand.claude(account, in: environment.home) else { return (true, false, false, false) }
        let keepsTerminal = runHere(ShellCommand.loginShellArguments(running: command), state: &state, renderer: &renderer)
        return (keepsTerminal, true, false, false)
    }

    /// Puts a `review` or `apply` answer in the state: the diff on top (replacing the shown one after `apply`), or the
    /// new settings with the diff gone, or a refusal as the note under the row.
    private func finishReview(_ result: ReviewResult, kind: LinkReviewKind, replacing: Bool, state: inout InteractiveState) {
        state.settingsNote = nil
        state.message = nil
        func closeShown() {
            if replacing, case .review = state.screen { InteractiveModel.pop(&state) }
        }
        switch result {
        case .review(let review):
            if replacing, case .review = state.screen {
                state.stack[state.stack.count - 1] = .review(review)
                state.selection = 0
            } else {
                InteractiveModel.push(.review(review), &state)
            }
        case .done(let load):
            closeShown()
            state.data.settings = load
        case .failed(let text):
            closeShown()
            state.settingsNote = SettingsNote(row: SettingsRow(kind), text: text)
        }
    }

    /// What the feed says about this command's app, through the app's `install.sh` read off the main actor; only the
    /// copy in `/Applications` is checked, the one the script installs over.
    private func updateDecision() async -> UpdateDecision {
        let script: URL
        switch CLIUpdate.script(in: environment.appBundle) {
        case .success(let url): script = url
        case .failure(let refusal): return .refused(refusal.message)
        }
        let updates = updates
        let check = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: updates.check(script))
            }
        }
        return CLIUpdate.decide(check, installedVersion: environment.appVersion, installedBuild: environment.appBuild)
    }

    /// Said just before the app is started for a settings request, from whatever thread the link starts it on: the
    /// line `Starting Workdeck on this Mac…` replaces the effect's notice until the answer (settings spec §5.7).
    private var startingApp: @Sendable () -> Void {
        let show = showWhileWaiting
        return {
            DispatchQueue.main.async {
                MainActor.assumeIsolated { show(StyledLine(TmuxRunner.startingApp, .dim)) }
            }
        }
    }

    /// Keys typed during the wait were meant for the old screen: replayed, a ⏎ could answer a question not yet seen.
    private func flushedAfterWaiting() -> Outcome {
        Outcome(dropsTypeAhead: true, quits: terminal.flushInput())
    }

    /// Asks the app about Closed-Lid Mode, off the main actor when the link is the real one.
    func lidView() async -> LidView {
        await appLink.lidStatus()
    }

    /// Asks the app for its settings, starting it when it is not running; `starting` runs just before it is started,
    /// from any thread.
    func settingsLoad(starting: @escaping @Sendable () -> Void) async -> SettingsLoad {
        await appLink.settingsReport(starting: starting)
    }

    /// The message line the view draws before running `effect`, when it may wait seconds for the app or tmux.
    nonisolated static func notice(before effect: InteractiveEffect) -> StyledLine? {
        switch effect {
        case .continueChat(_, _, here: false), .newChat(_, _, here: false):
            StyledLine(TmuxRunner.startingChat, .dim)
        case .attach: StyledLine("Attaching…", .dim)
        // The request can take up to ~30 s with the view waiting (the app waits for the switch, then applies).
        case .setLid(let on): StyledLine("Turning Closed-Lid Mode \(on ? "on" : "off")…", .dim)
        // Up to 10 s, plus an app start when it quit meanwhile.
        case .setSetting(let setting, _): SettingsScreen.changingNotice(setting)
        case .review: StyledLine(ReviewScreen.reading, .dim)
        case .applyReview(let review): StyledLine(ReviewScreen.applying(review.action), .dim)
        // Up to 15 s.
        case .addAccount(let name): AccountScreens.addingNotice(name)
        case .removeAccount(let name): AccountScreens.removingNotice(name)
        case .setAccountPower(let name, let on): AccountScreens.poweringNotice(name, on: on)
        // Up to 30 s: the app may scan every chat first.
        case .setDefaultAccount: StyledLine("Setting the default account…", .dim)
        case .signIn(let name): AccountScreens.signingInNotice(name)
        // Up to `TmuxSessions.callTimeout`, twice.
        case .endChat: StyledLine("Ending the chat…", .dim)
        // Up to `SystemUpdateScript.checkSeconds`.
        case .checkUpdate: StyledLine(CLIUpdate.checking, .dim)
        case .inviteMac: StyledLine("Making an invitation…", .dim)
        case .addMac(let mac): StyledLine("Adding \(CLIText.sanitized(mac.name))…", .dim)
        case .removeMac: StyledLine("Removing…", .dim)
        default: nil
        }
    }

    /// `brew install tmux` in this terminal, handed over as `claude` here is. Without Homebrew nothing runs and the
    /// message line says where to get it. A failed install says so; the data is read again either way, since tmux may
    /// be there now.
    private func installTmux(state: inout InteractiveState, renderer: inout FrameRenderer) -> Bool {
        guard let brew = environment.brew() else {
            state.message = StyledLine(DialogScreens.homebrewMissing, .error)
            return true
        }
        let (status, keepsTerminal) = handingOverTheTerminal(renderer: &renderer) {
            launcher.run([brew.path, "install", "tmux"])
        }
        switch status {
        case nil: state.message = StyledLine("brew could not be started.", .error)
        case 0? where environment.currentTmux() == nil:
            state.message = StyledLine("brew finished, but tmux wasn't found on this Mac.", .error)
        case 0?: state.message = nil
        case let code?: state.message = StyledLine("brew install tmux ended with an error (status \(code)).", .error)
        }
        return keepsTerminal
    }

    /// Runs `claude` here; the login shell's status 127 means it did not find `claude`.
    private func runHere(_ arguments: [String], state: inout InteractiveState, renderer: inout FrameRenderer) -> Bool {
        let (status, keepsTerminal) = handingOverTheTerminal(renderer: &renderer) { launcher.run(arguments) }
        switch status {
        case nil: state.message = StyledLine(ChatLaunchError.shellNotStarted.message, .error)
        case Self.commandNotFound: state.message = StyledLine("claude wasn't found in your login shell's PATH.", .error)
        default: break
        }
        return keepsTerminal
    }

    /// Attaches to the session `opened` names with the terminal handed over, as `claude` here. Everything that can
    /// fail (the app, the checks, the link, the new session) has run before: a refusal is the message line and the
    /// frame stays as it is. Returns whether the view keeps the terminal, whether the chat ran, so Home comes back,
    /// whether it was refused before the hand-over, and whether a Ctrl-C typed during the wait stopped it before the
    /// hand-over (the session keeps running, unattached, and the view quits). A sign-in's texts say so.
    private func attachInTmux(_ opened: Result<String, TmuxRunError>, runner: TmuxRunner, isSignIn: Bool = false,
                              state: inout InteractiveState,
                              renderer: inout FrameRenderer) -> (keepsTerminal: Bool, ran: Bool, refused: Bool, interrupted: Bool) {
        let name: String
        switch opened {
        case .success(let value): name = value
        case .failure(let error):
            state.message = StyledLine(error.message, .error)
            return (true, false, true, false)
        }
        // Keys typed while the view waited were typed blind: they must not reach the new chat, and a Ctrl-C among them
        // quits the view instead of attaching. Keys typed once the tmux client runs do reach the chat.
        if terminal.flushInput() { return (true, false, false, true) }
        let detachLine = isSignIn ? TmuxRunner.signInDetachLine : TmuxRunner.detachLine
        let (attached, keepsTerminal) = handingOverTheTerminal(renderer: &renderer) {
            runner.attach(name: name, detachLine: detachLine)
        }
        switch attached {
        case .success(0): state.message = nil
        case .success(let status):
            let what = isSignIn ? "sign-in" : "chat"
            state.message = StyledLine("The \(what) in Workdeck's tmux ended with an error (status \(status)).", .error)
        case .failure(let error):
            state.message = StyledLine(error.message, .error)
            return (keepsTerminal, false, false, false)
        }
        return (keepsTerminal, true, false, false)
    }

    /// A runner for Workdeck's tmux whose detach line goes through the terminal (by then handed over, so `\r\n`);
    /// `nil` with the message line when tmux is not installed.
    private func tmuxRunner(_ state: inout InteractiveState) -> TmuxRunner? {
        guard let tmux = environment.currentTmux() else {
            state.message = StyledLine(TmuxRunner.notInstalled, .error)
            return nil
        }
        let terminal = terminal
        return TmuxRunner(tmux: tmux, client: appLink, launcher: launcher, size: terminal.size,
                          call: environment.tmuxCall) { line in
            terminal.write(line + "\r\n")
        }
    }

    /// Hands the terminal to a child with the frame erased and the terminal as it was before the view, runs `body`,
    /// then takes it back on a fresh line with the input modes the child may have left on turned off, dropping the
    /// keys typed for the child that it did not read. Returns `body`'s result and whether raw mode came back.
    private func handingOverTheTerminal<Value>(renderer: inout FrameRenderer,
                                               _ body: () -> Value) -> (result: Value, keepsTerminal: Bool) {
        terminal.write(renderer.erase(width: terminal.size.columns))
        terminal.restore()
        let result = body()
        // Raw mode first: in a job sent to the background meanwhile it waits for `fg`, so nothing is written over
        // the shell's prompt, and the resets never turn off the modes of the shell that holds the terminal.
        let isRaw = (try? terminal.enterRawMode()) != nil
        terminal.write(ANSI.resetInputModes)
        let column = terminal.cursorColumn(timeout: Self.cursorReportWait)
        terminal.write(Self.freshLine(columns: terminal.size.columns, cursorColumn: column))
        guard isRaw else { return (result, false) }
        terminal.flushInput()
        terminal.write(ANSI.hideCursor)
        return (result, true)
    }

    /// The status a shell gives for a command it cannot find.
    nonisolated static let commandNotFound: Int32 = 127

    /// How long to wait for the terminal to say where the cursor is: over SSH the answer crosses the network. One
    /// that comes later is a key sequence the decoder drops.
    nonisolated static let cursorReportWait: Int32 = 300

    /// Puts the cursor at the start of an empty line wherever `claude` left it. With the cursor's column known, a new
    /// line only when it is not at a line's start, so the frame never continues `claude`'s last line (a terminal that
    /// rewraps when it narrows would join the two). Without it, as zsh does before its prompt: a row of spaces as wide
    /// as the terminal wraps to the next line only when the cursor was not at a line's start. Then `\r` and a cleared
    /// line.
    nonisolated static func freshLine(columns: Int, cursorColumn: Int?) -> String {
        switch cursorColumn {
        case 1?: "\r\u{1B}[2K"
        case .some: "\r\n\u{1B}[2K"
        case nil: String(repeating: " ", count: max(1, columns)) + "\r\u{1B}[2K"
        }
    }

    /// The instance named `name`, or `nil` with the message line saying it is gone (removed in the app meanwhile).
    private func instance(_ name: String, _ state: inout InteractiveState) -> ClaudeInstance? {
        if let instance = state.data.instances.first(where: { $0.name == name }) {
            return instance
        }
        state.message = StyledLine("No account named \"\(CLIText.sanitized(name))\".", .error)
        return nil
    }
}
