import Darwin
import Foundation

/// The interactive view (spec §5): reads keys, redraws the frame in place, refreshes the data and runs the model's
/// effects. Its event sources all run on the main queue, so they never overlap; while an effect waits (a chat scan
/// after `claude`), the others leave the state alone and keys wait their turn.
final class InteractiveLoop {
    private static let sessionsPeriod: Duration = .seconds(2)
    private static let macsPeriod: Duration = .seconds(2)
    private static let limitsPeriod: Duration = .seconds(10)
    private static let chatsPeriod: Duration = .seconds(30)
    /// How long a lone Escape waits for the rest of a key's sequence: long enough for one sent over a slow SSH link.
    static let escapeWait: DispatchTimeInterval = .milliseconds(100)

    private let environment: CLIEnvironment
    private let terminal: TerminalDevice
    /// Where keys are read: standard input, a pipe in tests.
    private let inputDescriptor: Int32
    private let dataSource = InteractiveDataSource()
    private var isLoadingTmux = false
    private var isTmuxReloadPending = false
    private var isLoadingLid = false
    private var isLoadingSettings = false
    private var isLoadingMacs = false
    private var macsLoadedAt = ContinuousClock.now
    /// A Mac is being added or a chat ended: Ctrl-C does not wait for it. The app ends the sign-in with the command, and the
    /// chat's lock goes with it.
    private var quitsAtOnce = false
    private let lidPeriod: Duration
    private let lidRead: @MainActor () async -> LidView
    /// Counts the effects run: an answer read before one changed the switch or a setting is stale and dropped.
    private var effectGeneration = 0
    private var lidLoadedAt = ContinuousClock.now
    private let effects: EffectRunner
    private let colorMode: ColorMode

    /// Read by tests; only the loop changes it.
    private(set) var state: InteractiveState
    /// `/update` was confirmed: the view has ended, and its caller installs (settings spec §5.6).
    private(set) var installsUpdate = false
    private var renderer = FrameRenderer()
    private var drawn: (lines: [StyledLine], columns: Int, rows: Int)?
    private var decoder = KeyDecoder()
    private var keys: [TerminalKey] = []
    private var isHandlingKeys = false
    /// Whether a key was handled: until then the first chat scan selects the newest chat, as the view opens on it.
    private var hasHandledKey = false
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

    /// `TerminalRestore.install()` comes first, before the terminal enters raw mode (`CLIRunner` calls it).
    init(environment: CLIEnvironment, terminal: TerminalDevice, launcher: ClaudeLaunching, input: Int32 = STDIN_FILENO,
         appLink: (any AppLinking)? = nil, updates: (any UpdateScriptRunning)? = nil, lidPeriod: Duration = .seconds(5),
         lidRead: (@MainActor () async -> LidView)? = nil) {
        self.lidPeriod = lidPeriod
        self.environment = environment
        state = InteractiveState(data: InteractiveData(macName: "", home: environment.home, instances: [], chatsScanned: false))
        self.terminal = terminal
        inputDescriptor = input
        colorMode = ColorMode.from(environment.variables)
        effects = EffectRunner(
            environment: environment,
            terminal: terminal,
            launcher: launcher,
            linkStore: ChatLinkStore(defaults: environment.appDefaults),
            dataSource: dataSource,
            appLink: appLink,
            updates: updates
        )
        let now = ContinuousClock.now
        loaded = (now, now, now)
        self.lidRead = lidRead ?? { [effects] in await effects.lidView() }
        effects.showWhileWaiting = { [weak self] line in self?.showWhileWaiting(line) }
    }

    /// Shows the view until it quits, then erases it and gives the terminal back as it was; returns the exit code.
    /// Home shows at once with the accounts' limits and the live sessions; the chats follow when the first scan of
    /// the transcripts is done, while keys already work (Ctrl-C included).
    func run() async -> Int32 {
        do {
            try terminal.enterRawMode()
        } catch {
            // Keys cannot be read without a terminal on standard input: wrong usage, as with no terminal at all.
            terminal.write(CLIHelp.text)
            return 2
        }
        terminal.write(ANSI.hideCursor)
        state = InteractiveModel.initialState(dataSource.loadWithoutChats(environment))
        state.now = environment.now()
        state.viewHeight = terminal.size.rows
        state.viewWidth = terminal.size.columns
        markLoaded()
        await withCheckedContinuation { continuation in
            finished = continuation
            startSources()
            redraw()
            reloadChats()
            reloadTmux()
        }
        return exitCode
    }

    // MARK: Event sources

    private func startSources() {
        let input = DispatchSource.makeReadSource(fileDescriptor: inputDescriptor, queue: .main)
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
        var pending = pollfd(fd: inputDescriptor, events: Int16(POLLIN), revents: 0)
        guard poll(&pending, 1, 0) > 0 else { return }
        var buffer = [UInt8](repeating: 0, count: 4096)
        let count = read(inputDescriptor, &buffer, buffer.count)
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
        if quitsAtOnce, new.contains(.controlC) { return quit() }
        guard !isHandlingKeys, !keys.isEmpty else { return }
        isHandlingKeys = true
        Task { await handleKeys() }
    }

    /// Keys in order, each with its effects run before the next; one handler at a time.
    private func handleKeys() async {
        defer { isHandlingKeys = false }
        while !keys.isEmpty, !isFinished {
            let key = keys.removeFirst()
            hasHandledKey = true
            state.now = environment.now()
            for effect in InteractiveModel.handle(key, &state, now: state.now) {
                if effect == .quit {
                    quit()
                    return
                }
                if effect == .loadLid {
                    // Read in the background: the screen shows at once and keys keep working while the app answers.
                    reloadLid()
                    continue
                }
                if effect == .loadSettings {
                    reloadSettings()
                    continue
                }
                if effect == .loadMacs {
                    reloadMacs(startsApp: true)
                    continue
                }
                // Typed after ⏎, so meant for `claude`: never for the view once `claude` is gone, an Escape read with ⏎
                // and waiting for the rest of its sequence included. A Ctrl-C among them still quits.
                if effect.runsClaude, dropTypeAhead() {
                    quit()
                    return
                }
                if let notice = EffectRunner.notice(before: effect) {
                    // Starting the app can take seconds: the view says it is at work before it waits.
                    state.message = notice
                    redraw()
                }
                switch effect {
                case .addMac, .endChat: quitsAtOnce = true
                default: break
                }
                await run(effect)
                quitsAtOnce = false
                if isFinished { return }
            }
        }
        redraw()
    }

    private func run(_ effect: InteractiveEffect) async {
        isRunningEffect = true
        effectGeneration += 1
        // The effect works on copies: other handlers may run while it waits, and must not see a half-changed state.
        var state = self.state
        var renderer = self.renderer
        let outcome = await effects.perform(effect, state: &state, renderer: &renderer)
        // Ctrl-C while a Mac was added or a chat ended: the terminal is the shell's already.
        guard !isFinished else { return }
        self.state = state
        self.renderer = renderer
        // The settings' read may have ended meanwhile; its starting line goes with it.
        if !isLoadingSettings, !isLoadingMacs { self.state.isStartingApp = false }
        // A resize while the effect reloaded the data was ignored: the height follows the terminal now.
        self.state.viewHeight = terminal.size.rows
        self.state.viewWidth = terminal.size.columns
        InteractiveModel.replaceData(self.state.data, &self.state)
        isRunningEffect = false
        markLoaded()
        reloadTmux()
        // `claude` erased the frame; the next draw starts a new one (the runner has set the new height).
        drawn = nil
        // A launch refused after a wait: the keys read meanwhile were typed for the chat too (the runner has flushed
        // the rest). A Ctrl-C typed during the wait, read or flushed, quits as it does anywhere.
        let interrupted = outcome.dropsTypeAhead && dropTypeAhead()
        if outcome.installsUpdate {
            installsUpdate = true
            quit()
        } else if !outcome.keepsTerminal {
            exitCode = 1
            quit()
        } else if outcome.quits || interrupted {
            quit()
        } else if outcome.reloadsSettings {
            reloadSettings()
        } else if let name = outcome.signsIn {
            // A sign-in after Add, as `claude` after ⏎: the keys typed while the app added the account go first, and a
            // Ctrl-C among them quits instead (the account stays added).
            if dropTypeAhead() {
                quit()
                return
            }
            let next = InteractiveEffect.signIn(name)
            if let notice = EffectRunner.notice(before: next) {
                // The view's own state: the local `state` above is the finished effect's copy.
                self.state.message = notice
                redraw()
            }
            await run(next)
        } else if waitsForSettings {
            // A settings read that ended while the effect ran was dropped (`/update` typed while the app starts).
            reloadSettings()
        }
    }

    /// Forgets the keys read and not handled yet, and any Escape waiting for the rest of its sequence; whether a
    /// Ctrl-C was among them.
    @discardableResult
    private func dropTypeAhead() -> Bool {
        let hadControlC = keys.contains(.controlC)
        keys.removeAll()
        decoder = KeyDecoder()
        escapeGeneration += 1
        return hadControlC
    }

    // MARK: Ticks, resizes and reloads

    private func ticked() {
        guard !isRunningEffect, !isFinished else { return }
        state.now = environment.now()
        let now = ContinuousClock.now
        if now - loaded.sessions >= Self.sessionsPeriod {
            loaded.sessions = now
            var data = state.data
            dataSource.loadSessions(into: &data, environment)
            InteractiveModel.replaceData(data, &state)
            reloadTmux()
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
        if state.screen == .lid || state.screen == .confirmLidOff, now - lidLoadedAt >= lidPeriod {
            reloadLid()
        }
        if state.stack.contains(.macs), now - macsLoadedAt >= Self.macsPeriod {
            // The app is started once, as the screen opens: whoever quits it meanwhile meant it.
            reloadMacs(startsApp: false)
        }
        if isWorking {
            state.spinnerFrame += 1
        }
        scheduleTick()
        redraw()
    }

    /// Scans the chats off the main actor; a result that arrives while an effect runs is dropped, since the effect
    /// reloads everything itself. The first scan selects the newest chat while no key has been handled.
    private func reloadChats() {
        guard !isLoadingChats else { return }
        isLoadingChats = true
        Task {
            let scanned = await dataSource.chats(environment)
            isLoadingChats = false
            guard !isRunningEffect, !isFinished else { return }
            let isFirst = !state.data.chatsScanned
            var data = state.data
            data.instances = scanned.instances
            data.off = scanned.off
            data.chats = scanned.chats
            data.defaultAccounts = scanned.defaultAccounts
            data.chatsScanned = true
            InteractiveModel.replaceData(data, &state)
            if isFirst, !hasHandledKey { InteractiveModel.selectNewestChat(&state) }
            redraw()
        }
    }

    /// Lists Workdeck's tmux sessions off the main actor, one list at a time; a result that arrives while an effect
    /// runs is dropped. A reload asked for while a list is in flight (that list may have started before an effect
    /// changed the sessions) starts one more list as soon as the current one ends.
    private func reloadTmux() {
        guard !isFinished, environment.currentTmux() != nil else { return }
        guard !isLoadingTmux else {
            isTmuxReloadPending = true
            return
        }
        isLoadingTmux = true
        Task {
            let names = await dataSource.tmuxSessions(environment)
            isLoadingTmux = false
            if isTmuxReloadPending {
                isTmuxReloadPending = false
                reloadTmux()
            }
            guard !isRunningEffect, !isFinished, names != state.data.tmuxSessions else { return }
            var data = state.data
            data.tmuxSessions = names
            InteractiveModel.replaceData(data, &state)
            redraw()
        }
    }

    /// Asks the app about Closed-Lid Mode off the main actor, one request at a time, so an app that does not answer never
    /// freezes the view. The answer is dropped while an effect runs, after one ran since the request started (it may have
    /// changed the switch), or once the view is finished.
    private func reloadLid() {
        guard !isLoadingLid else { return }
        isLoadingLid = true
        lidLoadedAt = ContinuousClock.now
        let generation = effectGeneration
        Task {
            let view = await lidRead()
            isLoadingLid = false
            lidLoadedAt = ContinuousClock.now
            guard !isRunningEffect, !isFinished, generation == effectGeneration, view != state.data.lid else { return }
            var data = state.data
            data.lid = view
            InteractiveModel.replaceData(data, &state)
            redraw()
        }
    }

    /// Asks the app for its settings off the main actor, one request at a time, starting the app when it is not running
    /// (the screen says so meanwhile). The answer is dropped while an effect runs (the effect's end asks again while
    /// `/settings` has none), after one ran since the request started (it may have changed a setting and brought the
    /// settings itself; `/settings` without settings asks again), or once the view is finished.
    private func reloadSettings() {
        guard !isLoadingSettings else { return }
        isLoadingSettings = true
        let generation = effectGeneration
        Task {
            // Called where the link starts the app, a dispatch queue for the real one.
            let load = await effects.settingsLoad {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self.startingApp() }
                }
            }
            isLoadingSettings = false
            // An effect that runs clears the starting line itself once it ends (`run`).
            guard !isRunningEffect, !isFinished else { return }
            state.isStartingApp = false
            if generation == effectGeneration {
                var data = state.data
                data.settings = load
                InteractiveModel.replaceData(data, &state)
            } else if waitsForSettings {
                reloadSettings()
            }
            redraw()
        }
    }

    /// Asks the app about other Macs, as `reloadLid` about Closed-Lid Mode.
    private func reloadMacs(startsApp: Bool) {
        guard !isLoadingMacs else { return }
        isLoadingMacs = true
        macsLoadedAt = ContinuousClock.now
        let generation = effectGeneration
        let isLooking = state.stack.contains(.addMac)
        let starting: @Sendable () -> Void = {
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self.startingApp() }
            }
        }
        Task {
            let load = await effects.macsLoad(isLooking: isLooking, starting: startsApp ? starting : nil)
            isLoadingMacs = false
            macsLoadedAt = ContinuousClock.now
            guard !isRunningEffect, !isFinished else { return }
            state.isStartingApp = false
            if generation == effectGeneration, state.stack.contains(.macs) {
                var data = state.data
                data.macs = load
                InteractiveModel.replaceData(data, &state)
            }
            redraw()
        }
    }

    /// A line from the effect that runs, such as the app being started for its request: drawn over the notice drawn
    /// before it, until the effect's own state replaces it.
    private func showWhileWaiting(_ line: StyledLine) {
        guard isRunningEffect, !isFinished else { return }
        state.message = line
        redraw()
    }

    /// `/settings` is open, on top or under a question such as `/update`'s, without an answer: one must be asked for.
    private var waitsForSettings: Bool {
        state.data.settings == nil && state.stack.contains(.settings)
    }

    /// The app is being started for `/settings` or `/macs`: its screen says so until the answer.
    private func startingApp() {
        guard isLoadingSettings || isLoadingMacs, !isFinished else { return }
        state.isStartingApp = true
        redraw()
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
        state.viewWidth = terminal.size.columns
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
    /// Hands the terminal to a child: `claude`, tmux, `brew`, or the update's `install.sh` once the view has ended.
    var runsClaude: Bool {
        switch self {
        case .continueChat, .newChat, .attach, .installTmux, .signIn, .installUpdate: true
        default: false
        }
    }
}
