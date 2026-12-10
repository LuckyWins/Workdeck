import Foundation

/// Does what the view's model asks beyond drawing: runs `claude` in this terminal, links and unlinks chats, and reloads
/// the data afterwards. Every launch clears `isLaunching`, a refused one too; a refusal is the view's message line and
/// stays on its screen, while Home comes back once `claude` has run (spec §5.5).
final class EffectRunner {
    private let environment: CLIEnvironment
    private let terminal: TerminalDevice
    private let launcher: ClaudeLaunching
    private let linkStore: ChatLinkStore
    private let dataSource: InteractiveDataSource

    init(environment: CLIEnvironment, terminal: TerminalDevice, launcher: ClaudeLaunching, linkStore: ChatLinkStore,
         dataSource: InteractiveDataSource = InteractiveDataSource()) {
        self.environment = environment
        self.terminal = terminal
        self.launcher = launcher
        self.linkStore = linkStore
        self.dataSource = dataSource
    }

    /// Runs `effect`, then reloads the data. Returns `false` when the terminal could not be put back in raw mode after
    /// `claude`, so the view cannot go on.
    @discardableResult
    func perform(_ effect: InteractiveEffect, state: inout InteractiveState, renderer: inout FrameRenderer) async -> Bool {
        var keepsTerminal = true
        var ranClaude = false
        switch effect {
        case .quit:
            return true
        case .continueChat(let chat, let account):
            state.isLaunching = false
            guard let owner = instance(chat.owner, &state), let target = instance(account, &state) else { break }
            switch ChatLaunch.prepare(chat: chat, target: target, owner: owner, linkStore: linkStore) {
            case .success(let arguments):
                keepsTerminal = runHere(arguments, state: &state, renderer: &renderer)
                ranClaude = true
            case .failure(let error): state.message = StyledLine(error.message, .error)
            }
        case .newChat(let folder, let account):
            state.isLaunching = false
            guard let target = instance(account, &state) else { break }
            switch ChatLaunch.newChat(folder: folder, target: target) {
            case .success(let arguments):
                keepsTerminal = runHere(arguments, state: &state, renderer: &renderer)
                ranClaude = true
            case .failure(let error): state.message = StyledLine(error.message, .error)
            }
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
        // The window may have changed size while `claude` ran: scrolling screens stop at their last row for this one.
        state.viewHeight = terminal.size.rows
        InteractiveModel.replaceData(await dataSource.load(environment), &state)
        if ranClaude { InteractiveModel.returnHome(&state) }
        return keepsTerminal
    }

    /// Hands the terminal to `claude` with the frame erased and the terminal as it was before the view, then takes it
    /// back on a fresh line with the input modes `claude` may have left on turned off, dropping the keys typed for
    /// `claude` that it did not read. The login shell's status 127 means it did not find `claude`.
    private func runHere(_ arguments: [String], state: inout InteractiveState, renderer: inout FrameRenderer) -> Bool {
        terminal.write(renderer.erase(width: terminal.size.columns))
        terminal.restore()
        switch launcher.run(arguments) {
        case nil: state.message = StyledLine(ChatLaunchError.shellNotStarted.message, .error)
        case Self.commandNotFound: state.message = StyledLine("claude wasn't found in your login shell's PATH.", .error)
        default: break
        }
        // Raw mode first: in a job sent to the background meanwhile it waits for `fg`, so nothing is written over
        // the shell's prompt, and the resets never turn off the modes of the shell that holds the terminal.
        let isRaw = (try? terminal.enterRawMode()) != nil
        terminal.write(ANSI.resetInputModes)
        let column = terminal.cursorColumn(timeout: Self.cursorReportWait)
        terminal.write(Self.freshLine(columns: terminal.size.columns, cursorColumn: column))
        guard isRaw else { return false }
        terminal.flushInput()
        terminal.write(ANSI.hideCursor)
        return true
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
