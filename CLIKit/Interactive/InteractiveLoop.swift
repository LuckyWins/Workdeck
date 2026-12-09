import Darwin
import Foundation

/// The interactive view (spec §5): reads keys, redraws the frame in place, refreshes the data and runs the model's
/// effects. Its event sources all run on the main queue, so they never overlap; while an effect waits (a chat scan
/// after `claude`), the others leave the state alone and keys wait their turn.
final class InteractiveLoop {
    private static let sessionsPeriod: Duration = .seconds(2)
    private static let limitsPeriod: Duration = .seconds(10)
    private static let chatsPeriod: Duration = .seconds(30)
    /// How long a lone Escape waits for the rest of a key's sequence.
    private static let escapeWait: DispatchTimeInterval = .milliseconds(50)

    private let environment: CLIEnvironment
    private let terminal: TerminalDevice
    private let dataSource = InteractiveDataSource()
    private let effects: EffectRunner
    private let colorMode: ColorMode

    private var state = InteractiveState(data: InteractiveData(macName: "", instances: []))
    private var renderer = FrameRenderer()
    private var drawn: (lines: [StyledLine], columns: Int, rows: Int)?
    private var decoder = KeyDecoder()
    private var keys: [TerminalKey] = []
    private var isHandlingKeys = false
    private var isRunningEffect = false
    private var isLoadingChats = false
    private var isFinished = false
    private var exitCode: Int32 = 0
    private var escapeGeneration = 0
    private var loaded: (sessions: ContinuousClock.Instant, limits: ContinuousClock.Instant, chats: ContinuousClock.Instant)
    private var input: DispatchSourceRead?
    private var resize: DispatchSourceSignal?
    private var tick: DispatchSourceTimer?
    private var tickInterval: DispatchTimeInterval?
    private var finished: CheckedContinuation<Void, Never>?

    init(environment: CLIEnvironment, terminal: TerminalDevice, launcher: ClaudeLaunching) {
        self.environment = environment
        self.terminal = terminal
        colorMode = ColorMode.from(environment.variables)
        effects = EffectRunner(
            environment: environment,
            terminal: terminal,
            launcher: launcher,
            linkStore: ChatLinkStore(defaults: environment.appDefaults),
            dataSource: dataSource
        )
        let now = ContinuousClock.now
        loaded = (now, now, now)
    }

    /// Shows the view until it quits, then erases it and gives the terminal back as it was; returns the exit code.
    func run() async -> Int32 {
        TerminalRestore.install()
        do {
            try terminal.enterRawMode()
        } catch {
            // Keys cannot be read without a terminal on standard input: wrong usage, as with no terminal at all.
            terminal.write(CLIHelp.text)
            return 2
        }
        terminal.write(ANSI.hideCursor)
        let data = await dataSource.load(environment)
        state = InteractiveModel.initialState(data)
        state.now = environment.now()
        state.viewHeight = terminal.size.rows
        markLoaded()
        redraw()
        await withCheckedContinuation { continuation in
            finished = continuation
            startSources()
        }
        return exitCode
    }

    // MARK: Event sources

    private func startSources() {
        let input = DispatchSource.makeReadSource(fileDescriptor: STDIN_FILENO, queue: .main)
        input.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.readInput() }
        }
        input.resume()
        self.input = input
        // `SIGWINCH` is ignored by default, so the source sees it without changing its action.
        let resize = DispatchSource.makeSignalSource(signal: SIGWINCH, queue: .main)
        resize.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.resized() }
        }
        resize.resume()
        self.resize = resize
        let tick = DispatchSource.makeTimerSource(queue: .main)
        tick.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.ticked() }
        }
        self.tick = tick
        scheduleTick()
        tick.resume()
    }

    private func stopSources() {
        input?.cancel()
        resize?.cancel()
        tick?.cancel()
    }

    /// A spinner's pace while a session works, otherwise once a second for ages and reloads.
    private func scheduleTick() {
        let interval: DispatchTimeInterval = isWorking ? .milliseconds(120) : .seconds(1)
        guard interval != tickInterval else { return }
        tickInterval = interval
        tick?.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(10))
    }

    // MARK: Keys

    private func readInput() {
        // The source can fire for bytes that are gone (typed for `claude`, then flushed); a read must never block.
        var pending = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
        guard poll(&pending, 1, 0) > 0 else { return }
        var buffer = [UInt8](repeating: 0, count: 4096)
        let count = read(STDIN_FILENO, &buffer, buffer.count)
        if count < 0, errno == EINTR || errno == EAGAIN { return }
        guard count > 0 else {
            // End of input or an error: the terminal is gone.
            quit()
            return
        }
        enqueue(decoder.feed(Array(buffer[..<count])))
        if decoder.hasPendingEscape {
            escapeGeneration += 1
            let generation = escapeGeneration
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.escapeWait) { [weak self] in
                MainActor.assumeIsolated { self?.flushEscape(generation) }
            }
        }
    }

    /// No more bytes came after an Escape: it was the key itself.
    private func flushEscape(_ generation: Int) {
        guard generation == escapeGeneration, decoder.hasPendingEscape else { return }
        enqueue(decoder.flushPendingEscape())
    }

    private func enqueue(_ new: [TerminalKey]) {
        keys += new
        guard !isHandlingKeys, !keys.isEmpty else { return }
        isHandlingKeys = true
        Task { await handleKeys() }
    }

    /// Keys in order, each with its effects run before the next; one handler at a time.
    private func handleKeys() async {
        defer { isHandlingKeys = false }
        while !keys.isEmpty, !isFinished {
            let key = keys.removeFirst()
            state.now = environment.now()
            for effect in InteractiveModel.handle(key, &state, now: state.now) {
                if effect == .quit {
                    quit()
                    return
                }
                if effect.runsClaude {
                    // Typed after ⏎, so meant for `claude`: never for the view once `claude` is gone.
                    keys.removeAll()
                }
                await run(effect)
                if isFinished { return }
            }
        }
        redraw()
    }

    private func run(_ effect: InteractiveEffect) async {
        isRunningEffect = true
        // The effect works on copies: other handlers may run while it waits, and must not see a half-changed state.
        var state = self.state
        var renderer = self.renderer
        let keepsTerminal = await effects.perform(effect, state: &state, renderer: &renderer)
        self.state = state
        self.renderer = renderer
        isRunningEffect = false
        markLoaded()
        // `claude` erased the frame and the window may have changed size meanwhile.
        drawn = nil
        self.state.viewHeight = terminal.size.rows
        if !keepsTerminal {
            exitCode = 1
            quit()
        }
    }

    // MARK: Ticks, resizes and reloads

    private func ticked() {
        guard !isRunningEffect, !isFinished else { return }
        state.now = environment.now()
        let now = ContinuousClock.now
        if now - loaded.sessions >= Self.sessionsPeriod {
            loaded.sessions = now
            var data = state.data
            data.sessions = dataSource.sessions(environment)
            InteractiveModel.replaceData(data, &state)
        }
        if now - loaded.limits >= Self.limitsPeriod {
            loaded.limits = now
            var data = state.data
            data.limits = dataSource.limits(environment)
            data.thresholds = dataSource.thresholds(environment)
            InteractiveModel.replaceData(data, &state)
        }
        if now - loaded.chats >= Self.chatsPeriod {
            loaded.chats = now
            reloadChats()
        }
        if isWorking {
            state.spinnerFrame += 1
        }
        scheduleTick()
        redraw()
    }

    /// Scans the chats off the main actor; a result that arrives while an effect runs is dropped, since the effect
    /// reloads everything itself.
    private func reloadChats() {
        guard !isLoadingChats else { return }
        isLoadingChats = true
        Task {
            let scanned = await dataSource.chats(environment)
            isLoadingChats = false
            guard !isRunningEffect, !isFinished else { return }
            var data = state.data
            data.instances = scanned.instances
            data.chats = scanned.chats
            data.defaultAccounts = scanned.defaultAccounts
            InteractiveModel.replaceData(data, &state)
            redraw()
        }
    }

    private var isWorking: Bool {
        state.data.sessions.contains { $0.status == .working || $0.status == .compacting }
    }

    private func markLoaded() {
        let now = ContinuousClock.now
        loaded = (now, now, now)
    }

    private func resized() {
        guard !isRunningEffect, !isFinished else { return }
        state.viewHeight = terminal.size.rows
        // Scrolling screens stop at their last row for the new height.
        InteractiveModel.replaceData(state.data, &state)
        redraw()
    }

    // MARK: Drawing and quitting

    /// Draws the state when its lines or the terminal's size changed since the last draw.
    private func redraw() {
        guard !isFinished else { return }
        let size = terminal.size
        let lines = InteractiveModel.lines(state, width: size.columns, height: size.rows, now: state.now)
        if let drawn, drawn.lines == lines, drawn.columns == size.columns, drawn.rows == size.rows { return }
        drawn = (lines, size.columns, size.rows)
        terminal.write(renderer.draw(lines, width: size.columns, mode: colorMode))
    }

    private func quit() {
        guard !isFinished else { return }
        isFinished = true
        stopSources()
        terminal.write(renderer.erase(width: terminal.size.columns))
        terminal.write(ANSI.showCursor)
        terminal.restore()
        finished?.resume()
        finished = nil
    }
}

private extension InteractiveEffect {
    var runsClaude: Bool {
        switch self {
        case .continueChat, .newChat: true
        default: false
        }
    }
}
