import Foundation

/// Does what the view's model asks beyond drawing: runs `claude` in this terminal or in Workdeck's tmux, attaches to
/// a chat there, links and unlinks chats, and reloads the data afterwards. Every launch clears `isLaunching`, a refused
/// one too; a refusal is the view's message line and stays on its screen, while Home comes back once the chat has run
/// or been detached from (spec §5.5).
final class EffectRunner {
    private let environment: CLIEnvironment
    private let terminal: TerminalDevice
    private let launcher: ClaudeLaunching
    private let linkStore: ChatLinkStore
    private let dataSource: InteractiveDataSource
    private let appLink: any AppLinking

    init(environment: CLIEnvironment, terminal: TerminalDevice, launcher: ClaudeLaunching, linkStore: ChatLinkStore,
         dataSource: InteractiveDataSource = InteractiveDataSource(), appLink: (any AppLinking)? = nil) {
        self.environment = environment
        self.terminal = terminal
        self.launcher = launcher
        self.linkStore = linkStore
        self.dataSource = dataSource
        self.appLink = appLink ?? AppLinkClient.standard(environment)
    }

    /// Runs `effect`, then reloads the data. Returns `false` when the terminal could not be put back in raw mode after
    /// the chat, so the view cannot go on.
    @discardableResult
    func perform(_ effect: InteractiveEffect, state: inout InteractiveState, renderer: inout FrameRenderer) async -> Bool {
        var keepsTerminal = true
        var ranClaude = false
        switch effect {
        case .quit:
            return true
        case .continueChat(let chat, let account, let here):
            state.isLaunching = false
            guard let owner = instance(chat.owner, &state), let target = instance(account, &state) else { break }
            if here {
                switch ChatLaunch.prepare(chat: chat, target: target, owner: owner, linkStore: linkStore) {
                case .success(let arguments):
                    keepsTerminal = runHere(arguments, state: &state, renderer: &renderer)
                    ranClaude = true
                case .failure(let error): state.message = StyledLine(error.message, .error)
                }
                break
            }
            // Checked before anything is linked: the chat's ID names its tmux session.
            guard let runner = tmuxRunner(&state) else { break }
            guard let name = WorkdeckTmux.sessionName(forChat: chat.id) else {
                state.message = StyledLine(ChatLaunchError.unsafeID.message, .error)
                break
            }
            switch ChatLaunch.prepare(chat: chat, target: target, owner: owner, linkStore: linkStore) {
            case .success(let arguments):
                // `prepare` refuses a chat without its folder.
                guard let cwd = chat.cwd else { break }
                (keepsTerminal, ranClaude) = runInTmux(state: &state, renderer: &renderer) {
                    runner.start(name: name, directory: URL(filePath: cwd), command: arguments)
                }
            case .failure(let error): state.message = StyledLine(error.message, .error)
            }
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
            switch ChatLaunch.newChat(folder: folder, target: target, sessionID: id) {
            case .success(let arguments):
                (keepsTerminal, ranClaude) = runInTmux(state: &state, renderer: &renderer) {
                    runner.start(name: id, directory: folder, command: arguments)
                }
            case .failure(let error): state.message = StyledLine(error.message, .error)
            }
        case .attach(let id):
            state.isLaunching = false
            guard let runner = tmuxRunner(&state) else { break }
            (keepsTerminal, ranClaude) = runInTmux(state: &state, renderer: &renderer) { runner.attach(name: id) }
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
        }
        state.now = environment.now()
        // The window may have changed size while the chat ran: scrolling screens stop at their last row for this one.
        state.viewHeight = terminal.size.rows
        InteractiveModel.replaceData(await dataSource.load(environment), &state)
        if ranClaude { InteractiveModel.returnHome(&state) }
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

    /// Runs a tmux runner's start or attach with the terminal handed over, as `claude` here; a failure (the app, no
    /// session, tmux itself) is the message line, with nothing launched. Returns whether the view keeps the terminal
    /// and whether the chat ran, so Home comes back.
    private func runInTmux(state: inout InteractiveState, renderer: inout FrameRenderer,
                           _ run: () -> Result<Int32, TmuxRunError>) -> (keepsTerminal: Bool, ran: Bool) {
        let (result, keepsTerminal) = handingOverTheTerminal(renderer: &renderer, run)
        switch result {
        case .success: return (keepsTerminal, true)
        case .failure(let error):
            state.message = StyledLine(error.message, .error)
            return (keepsTerminal, false)
        }
    }

    /// A runner for Workdeck's tmux whose detach line goes through the terminal (by then handed over, so `\r\n`);
    /// `nil` with the message line when tmux is not installed.
    private func tmuxRunner(_ state: inout InteractiveState) -> TmuxRunner? {
        guard let tmux = environment.tmux else {
            state.message = StyledLine(Self.tmuxMissing, .error)
            return nil
        }
        let terminal = terminal
        return TmuxRunner(tmux: tmux, client: appLink, launcher: launcher, size: terminal.size) { line in
            terminal.write(line + "\r\n")
        }
    }

    /// Hands the terminal to a child with the frame erased and the terminal as it was before the view, runs `body`,
    /// then takes it back on a fresh line with the input modes the child may have left on turned off, dropping the
    /// keys typed for the child that it did not read. Returns `body`'s result and whether raw mode came back.
    private func handingOverTheTerminal<Result>(renderer: inout FrameRenderer,
                                                _ body: () -> Result) -> (result: Result, keepsTerminal: Bool) {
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

    /// A chat asked to run in tmux without tmux installed (the model asks for tmux only while it is).
    nonisolated static let tmuxMissing = "tmux is not installed on this Mac."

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
