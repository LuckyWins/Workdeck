import Foundation

/// The interactive view as a pure state machine: keys change the state and ask for effects, screens draw it.
/// Keys (spec §5): ↑↓ move, ⏎ acts, Esc goes back or clears a filter, Ctrl-C quits from anywhere, Tab picks the
/// account, `/` opens commands, typing filters; in a question box a digit picks its choice. PgUp and PgDn move a page
/// in the lists of Chats and New chat and scroll Limits and Help.
nonisolated enum InteractiveModel {
    /// Home, with the newest chat selected (spec §5.1's mock).
    static func initialState(_ data: InteractiveData) -> InteractiveState {
        var state = InteractiveState(data: data)
        selectNewestChat(&state)
        return state
    }

    /// Home again once `claude` exits (spec §5.5): the screens above it, where they were left and the filter go, and
    /// the newest chat is selected, which is the one just continued or started once the data is reloaded.
    static func returnHome(_ state: inout InteractiveState) {
        state.stack = [.home]
        state.saved = []
        state.filter = ""
        state.commandMenu = nil
        selectNewestChat(&state)
    }

    /// `/settings` again once a sign-in's `claude` exits or is detached from (settings spec §5.4): the screens above it
    /// and the last note go. The loop then asks the app again (`.loadSettings`), which has the email by then; the
    /// rows shown meanwhile are the last answer's, so the selection stays on the account.
    static func returnToSettings(_ state: inout InteractiveState) {
        while state.stack.count > 1, state.screen != .settings { pop(&state) }
        state.commandMenu = nil
        state.settingsNote = nil
    }

    /// What `/update`'s check found (settings spec §5.6): the question for a newer version, otherwise a line under the
    /// command line, the view staying where it is. The notice drawn while it waited goes.
    static func showUpdate(_ decision: UpdateDecision, _ state: inout InteractiveState) {
        state.message = nil
        switch decision {
        case .offer(let from, let to): push(.confirmUpdate(from: from, to: to), &state)
        case .upToDate(let version): state.message = StyledLine(CLIUpdate.upToDate(version))
        case .refused(let text): state.message = StyledLine(text, .error)
        }
    }

    /// On `/settings`, `row` once it is there; the selection stays otherwise.
    static func selectSettingsRow(_ row: SettingsRow, _ state: inout InteractiveState) {
        select(row.key, fallback: state.selection, &state)
    }

    /// On Home, the first of Recent chats, or the first row without one.
    static func selectNewestChat(_ state: inout InteractiveState) {
        state.selection = HomeScreen.items(state).firstIndex { if case .chat = $0 { true } else { false } } ?? 0
    }

    static func handle(_ key: TerminalKey, _ state: inout InteractiveState, now: Date) -> [InteractiveEffect] {
        state.now = now
        if key == .controlC { return [.quit] }
        // `claude` is about to take the terminal: a second ⏎ must not launch it twice.
        guard !state.isLaunching else { return [] }
        state.message = nil
        // What was typed there and the invitation go as `/macs` closes, whichever way.
        defer {
            if !state.stack.contains(.macs) {
                state.macs = MacsEntry()
                state.data.macs = nil
            }
        }
        if state.commandMenu != nil { return handleCommandMenu(key, &state) }
        switch state.screen {
        case .home: return handleHome(key, &state)
        case .accountPicker(let picker): return handlePicker(key, picker, &state)
        case .chats: return handleChats(key, &state)
        case .actions(let chat): return handleActions(key, chat, &state)
        case .projectActions(let project): return handleProjectActions(key, project, &state)
        case .confirm(let confirmation): return handleConfirm(key, confirmation, &state)
        case .confirmEnd(let question): return handleChoice(key, count: DialogScreens.endChoices.count, &state) { index, state in
            guard index == 0 else { return [] }
            // Back on the list: the chat's actions are no screen to come back to once it ended.
            if case .actions = state.screen { pop(&state) }
            return [.endChat(question)]
        }
        case .installTmux: return handleChoice(key, count: DialogScreens.installChoices.count, &state) { index, state in
            index == 0 ? ContinueFlow.install(&state) : []
        }
        case .runHere(let question): return handleChoice(key, count: DialogScreens.runHereChoices.count, &state) { index, state in
            switch index {
            case 0: state.isLaunching = true; return [question.then]
            case 1: push(.installTmux, &state); return []
            default: return []
            }
        }
        case .newChat: return handleNewChat(key, &state)
        case .lid: return handleLid(key, &state)
        case .confirmLidOff: return handleChoice(key, count: LidScreen.offChoices.count, &state) { index, _ in
            index == 0 ? [.setLid(false)] : []
        }
        case .settings: return handleSettings(key, &state)
        case .batteryFloor: return handleChoice(key, count: BatteryFloor.options.count, &state) { index, state in
            let floor = BatteryFloor.options[index]
            return floor == state.data.settings?.report?.batteryFloor ? [] : change(.batteryFloor, to: .int(floor), &state)
        }
        case .fetchUsageWarning: return handleChoice(key, count: SettingsScreen.fetchUsageChoices.count, &state) { index, state in
            index == 0 ? change(.fetchUsage, to: .bool(true), &state) : []
        }
        case .review: return handleReview(key, &state)
        case .confirmReview(let review): return handleChoice(key, count: ReviewScreen.choices(review.action).count, &state) { index, _ in
            index == 0 ? [.applyReview(review)] : []
        }
        case .accountActions(let name): return handleAccountActions(key, name, &state)
        case .addAccount: return handleAddAccount(key, &state)
        case .confirmRemove(let name): return handleChoice(key, count: AccountScreens.removeChoices.count, &state) { index, state in
            guard index == 0 else { return [] }
            // Back on `/settings`: the actions of an account that goes are no screen to come back to.
            if case .accountActions = state.screen { pop(&state) }
            state.settingsNote = nil
            return [.removeAccount(name)]
        }
        case .confirmUpdate: return handleChoice(key, count: CLIUpdate.choices.count, &state) { index, _ in
            index == 0 ? [.installUpdate] : []
        }
        case .macs: return handleMacs(key, &state)
        case .addMac: return handleAddMac(key, &state)
        case .macActions(let row): return handleMacActions(key, row, &state)
        case .confirmRemoveMac(let row): return handleChoice(key, count: MacsScreen.removeChoices.count, &state) { index, _ in
            index == 0 ? [.removeMac(row.id, wasConnected: row.isConnected)] : []
        }
        default: return handleOther(key, &state)
        }
    }

    /// New data from the loop; the selection stays on the same item (a chat by its row ID, a session by its ID)
    /// wherever it moved, or stays at its place when the item is gone.
    static func replaceData(_ data: InteractiveData, _ state: inout InteractiveState) {
        let key = selectedKey(state)
        state.data = data
        // The Chats filter by an account that was turned off (or removed) meanwhile is no filter.
        if let account = state.chatsAccount, !data.enabledInstances.contains(where: { $0.name == account }) {
            state.chatsAccount = nil
        }
        select(key, fallback: state.selection, &state)
    }

    /// The top screen's lines; the command menu is part of each screen's footer (`ScreenParts.footer`), so the
    /// screen makes room for it.
    static func lines(_ state: InteractiveState, width: Int, height: Int, now: Date,
                      calendar: Calendar = .current) -> [StyledLine] {
        let lines: [StyledLine] = switch state.screen {
        case .home: HomeScreen.lines(state, width: width, height: height, now: now, calendar: calendar)
        case .limits: LimitsScreen.lines(state, width: width, height: height, now: now, calendar: calendar)
        case .help: HelpScreen.lines(state, width: width, height: height)
        case .lid: LidScreen.lines(state, width: width, height: height)
        case .confirmLidOff: LidScreen.offLines(state, width: width, height: height)
        case .note(let text): DialogScreens.noteLines(text, state: state)
        case .accountPicker(let picker): AccountPickerScreen.lines(state, picker: picker, width: width, height: height)
        case .confirm(let confirmation):
            DialogScreens.confirmationLines(state, confirmation: confirmation, width: width, height: height)
        case .confirmEnd(let question): DialogScreens.endLines(state, question: question, width: width, height: height)
        case .installTmux: DialogScreens.installLines(state, width: width, height: height)
        case .runHere(let question): DialogScreens.runHereLines(state, question: question, width: width, height: height)
        case .newChat: NewChatScreen.lines(state, width: width, height: height)
        case .chats: ChatsScreen.lines(state, width: width, height: height, now: now)
        case .actions(let chat): ActionsScreen.lines(state, chat: chat, width: width, height: height)
        case .projectActions(let project): ActionsScreen.projectLines(state, project: project, width: width, height: height)
        case .settings: SettingsScreen.lines(state, width: width, height: height)
        case .batteryFloor: SettingsScreen.batteryFloorLines(state, width: width, height: height)
        case .fetchUsageWarning: SettingsScreen.fetchUsageLines(state, width: width, height: height)
        case .review(let review): ReviewScreen.lines(state, review: review, width: width, height: height)
        case .confirmReview(let review): ReviewScreen.confirmLines(state, review: review, width: width, height: height)
        case .accountActions(let name): AccountScreens.actionsLines(state, name: name, width: width, height: height)
        case .addAccount: AccountScreens.addLines(state, width: width, height: height)
        case .confirmRemove(let name): AccountScreens.removeLines(state, name: name, width: width, height: height)
        case .confirmUpdate(let from, let to): DialogScreens.updateLines(state, from: from, to: to, width: width, height: height)
        case .macs: MacsScreen.lines(state, width: width, height: height, calendar: calendar)
        case .addMac: MacsScreen.addLines(state, width: width, height: height)
        case .macActions(let row): MacsScreen.actionLines(state, row: row, width: width, height: height)
        case .confirmRemoveMac(let row): MacsScreen.removeLines(state, row: row, width: width, height: height)
        }
        // Never taller than the terminal less a row, never wider than its width less a column.
        return lines.prefix(max(0, height - 1)).map { $0.cut(to: max(0, width - 1)) }
    }

    // MARK: Items and navigation

    /// The identities of the top screen's selectable rows, in order; `selection` indexes them.
    static func itemKeys(_ state: InteractiveState) -> [String] {
        switch state.screen {
        case .home: HomeScreen.items(state).map(\.key)
        case .accountPicker(let picker): picker.choices.map { "account:" + $0 }
        case .chats: ChatsScreen.rows(state, now: state.now).map(\.key)
        case .actions(let chat): ActionsScreen.items(for: chat, in: state.data).map(\.key)
        case .projectActions: ActionsScreen.projectItems().map(\.key)
        case .confirm(let confirmation):
            DialogScreens.confirmChoices(inTmux: confirmation.inTmux).indices.map { "confirm:\($0)" }
        case .confirmEnd: DialogScreens.endChoices.indices.map { "end:\($0)" }
        case .newChat: NewChatScreen.rows(state).map(\.key)
        case .installTmux: DialogScreens.installChoices.indices.map { "install:\($0)" }
        case .runHere: DialogScreens.runHereChoices.indices.map { "runHere:\($0)" }
        case .confirmLidOff: LidScreen.offChoices.indices.map { "lidOff:\($0)" }
        case .settings: SettingsScreen.itemKeys(state)
        case .batteryFloor: BatteryFloor.options.map { "floor:\($0)" }
        case .fetchUsageWarning: SettingsScreen.fetchUsageChoices.indices.map { "fetchUsage:\($0)" }
        case .confirmReview(let review): ReviewScreen.choices(review.action).indices.map { "review:\($0)" }
        case .accountActions(let name): AccountScreens.actions(for: name, report: state.data.settings?.report).map(\.key)
        case .confirmRemove: AccountScreens.removeChoices.indices.map { "remove:\($0)" }
        case .confirmUpdate: CLIUpdate.choices.indices.map { "update:\($0)" }
        case .macs: MacsScreen.itemKeys(state)
        case .addMac: MacsScreen.addKeys(state)
        case .macActions(let row): MacsScreen.actions(row).map { "mac-action:" + $0 }
        case .confirmRemoveMac: MacsScreen.removeChoices.indices.map { "remove-mac:\($0)" }
        case .review: (0...scrollLimit(state)).map { "review-scroll:\($0)" }
        case .limits: (0...scrollLimit(state)).map { "limits:\($0)" }
        case .help: (0...scrollLimit(state)).map { "help:\($0)" }
        default: []
        }
    }

    /// The last first-row a scrolling screen can show: the view stops when its last row is, so every ↑ moves it.
    private static func scrollLimit(_ state: InteractiveState) -> Int {
        let visible = ScreenParts.visibleRows(height: state.viewHeight, state: state)
        return switch state.screen {
        case .limits: max(0, LimitsScreen.rows(state, now: state.now).count - visible)
        case .help: max(0, HelpScreen.rowCount - visible)
        case .review(let review): max(0, ReviewScreen.rows(review, instances: state.data.instances, width: state.viewWidth).count - visible)
        default: 0
        }
    }

    /// The rows PgUp and PgDn move: a page of the top screen's list as it is drawn; 1 on screens without one.
    private static func pageSize(_ state: InteractiveState) -> Int {
        let rows = switch state.screen {
        case .chats: ChatsScreen.visibleRows(height: state.viewHeight, state: state)
        case .newChat: NewChatScreen.visibleRows(height: state.viewHeight, state: state)
        case .limits, .help, .review: ScreenParts.visibleRows(height: state.viewHeight, state: state)
        default: 1
        }
        return max(1, rows)
    }

    static func selectedKey(_ state: InteractiveState) -> String? {
        let keys = itemKeys(state)
        return keys.indices.contains(state.selection) ? keys[state.selection] : nil
    }

    /// Opens `screen` on top, remembering where the one below was left.
    static func push(_ screen: Screen, _ state: inout InteractiveState) {
        state.saved.append(SavedPosition(selection: state.selection, filter: state.filter, key: selectedKey(state)))
        state.stack.append(screen)
        state.selection = 0
        state.filter = ""
    }

    /// Back to the screen below, where it was left; nothing on Home.
    static func pop(_ state: inout InteractiveState) {
        guard state.stack.count > 1 else { return }
        state.stack.removeLast()
        let position = state.saved.popLast() ?? SavedPosition(selection: 0, filter: "", key: nil)
        state.filter = position.filter
        select(position.key, fallback: position.selection, &state)
    }

    /// Runs `/name` from the command menu.
    static func runCommand(_ name: String, _ state: inout InteractiveState) -> [InteractiveEffect] {
        let screen: Screen
        switch name {
        case "chats": screen = .chats
        case "limits": screen = .limits
        case "new": screen = .newChat
        case "help": screen = .help
        case "lid": screen = .lid
        case "settings": screen = .settings
        case "macs": screen = .macs
        // Checked where it is typed: the question opens on top, a line says why not.
        case "update": return [.checkUpdate]
        case "exit": return [.quit]
        default:
            state.message = StyledLine("No command \"/\(CLIText.sanitized(name))\".", .error)
            return []
        }
        // Back to Home first, so alternating commands never grows the stack.
        while state.stack.count > 1 { pop(&state) }
        push(screen, &state)
        if screen == .chats { selectFirstChat(&state) }
        if screen == .lid {
            // The last answer may be old: the screen says it is asking until the new one is in.
            state.data.lid = nil
            return [.loadLid]
        }
        if screen == .settings {
            state.data.settings = nil
            state.settingsNote = nil
            return [.loadSettings]
        }
        if screen == .macs {
            state.macs = MacsEntry()
            state.data.macs = nil
            return [.loadMacs]
        }
        return []
    }

    private static func select(_ key: String?, fallback: Int, _ state: inout InteractiveState) {
        let keys = itemKeys(state)
        if let key, let index = keys.firstIndex(of: key) {
            state.selection = index
        } else {
            state.selection = max(0, min(fallback, keys.count - 1))
        }
    }

    static func move(_ delta: Int, _ state: inout InteractiveState) {
        let count = itemKeys(state).count
        state.selection = max(0, min(state.selection + delta, count - 1))
    }

    /// ⏎ on a chat: continues it with its Default Account or owner, after the open-chat warning when it applies.
    private static func open(_ chat: ChatSummary, _ state: inout InteractiveState) -> [InteractiveEffect] {
        ContinueFlow.start(chat, target: ContinueFlow.defaultTarget(for: chat, data: state.data), state: &state)
    }

    // MARK: Home

    private static func handleHome(_ key: TerminalKey, _ state: inout InteractiveState) -> [InteractiveEffect] {
        let items = HomeScreen.items(state)
        let item = items.indices.contains(state.selection) ? items[state.selection] : nil
        switch key {
        case .up: move(-1, &state)
        case .down: move(1, &state)
        case .enter:
            switch item {
            case .session(let session):
                if let name = state.data.tmuxName(for: session) { return [.attach(name)] }
                push(.note(note(for: session)), &state)
            case .chat(let chat): return open(chat, &state)
            case nil: break
            }
        case .tab:
            guard case .chat(let chat) = item else { break }
            push(.accountPicker(AccountPicker(purpose: .continueChat(chat), choices: state.data.enabledInstances.map(\.name))), &state)
        case .escape:
            if !state.filter.isEmpty { setHomeFilter("", &state) }
        case .backspace:
            if !state.filter.isEmpty { setHomeFilter(String(state.filter.dropLast()), &state) }
        case .character("/") where state.filter.isEmpty:
            openCommandMenu(&state)
        case .character("i") where state.filter.isEmpty && state.data.tmux == nil:
            push(.installTmux, &state)
        case .character(let character):
            setHomeFilter(state.filter + String(character), &state)
        default: break
        }
        return []
    }

    /// Filters Recent chats; the selected chat stays selected while the filter still finds it, otherwise the first
    /// chat found is.
    private static func setHomeFilter(_ filter: String, _ state: inout InteractiveState) {
        let key = selectedKey(state)
        state.filter = filter
        let items = HomeScreen.items(state)
        if let key, key.hasPrefix("chat:"), let index = items.firstIndex(where: { $0.key == key }) {
            state.selection = index
        } else if let index = items.firstIndex(where: { if case .chat = $0 { true } else { false } }) {
            state.selection = index
        } else {
            state.selection = max(0, min(state.selection, items.count - 1))
        }
    }

    /// Spec §5.6: a session outside Workdeck's tmux cannot be attached over SSH. Only a Claude Code chat can be
    /// continued from here.
    static func note(for session: ClaudeSession) -> String {
        let project = CLIText.sanitized(session.projectName)
        let first = "\(project) runs in \(CLIText.sanitized(session.hostName)) on this Mac and can't be attached from here."
        guard session.agent == .claudeCode else { return first }
        return first + "\nIts chat can be continued, but not while it is open there."
    }

    // MARK: Command menu

    /// `/` with nothing typed: the menu opens on its first row, whatever was highlighted when it last closed.
    private static func openCommandMenu(_ state: inout InteractiveState) {
        state.commandMenu = ""
        state.commandSelection = 0
    }

    private static func handleCommandMenu(_ key: TerminalKey, _ state: inout InteractiveState) -> [InteractiveEffect] {
        guard let typed = state.commandMenu else { return [] }
        switch key {
        case .escape: state.commandMenu = nil
        case .up: state.commandSelection = max(0, state.commandSelection - 1)
        case .down: state.commandSelection = max(0, min(state.commandSelection + 1, CommandMenu.matches(typed).count - 1))
        case .backspace:
            state.commandMenu = typed.isEmpty ? nil : String(typed.dropLast())
            state.commandSelection = 0
        case .character(let character):
            state.commandMenu = typed + String(character)
            state.commandSelection = 0
        case .enter:
            state.commandMenu = nil
            // ⏎ runs the selected row; nothing matching is an unknown command.
            let matches = CommandMenu.matches(typed)
            let name = matches.indices.contains(state.commandSelection)
                ? String(matches[state.commandSelection].name.dropFirst()) : typed
            state.commandSelection = 0
            return runCommand(name, &state)
        default: break
        }
        return []
    }

    // MARK: Account picker

    private static func handlePicker(_ key: TerminalKey, _ picker: AccountPicker,
                                     _ state: inout InteractiveState) -> [InteractiveEffect] {
        switch key {
        case .up: move(-1, &state)
        case .down: move(1, &state)
        case .enter: return choose(state.selection, in: picker, &state)
        case .character(let character):
            if let digit = character.wholeNumberValue, character.isASCII, digit >= 1 {
                return choose(digit - 1, in: picker, &state)
            }
        case .escape: pop(&state)
        default: break
        }
        return []
    }

    private static func choose(_ index: Int, in picker: AccountPicker, _ state: inout InteractiveState) -> [InteractiveEffect] {
        guard picker.choices.indices.contains(index) else { return [] }
        let account = picker.choices[index]
        popFlow(&state)
        switch picker.purpose {
        case .continueChat(let chat): return ContinueFlow.start(chat, target: account, state: &state)
        case .newChat(let folder, let project): return ContinueFlow.launchNew(in: folder, project: project, account: account, state: &state)
        case .link(let chat): return [.link(chat, account)]
        case .unlink(let chat): return [.unlink(chat, account)]
        case .defaultAccount(let project): return [.setDefaultAccount(project: project, account: index == 0 ? nil : account)]
        }
    }

    /// Closes the picker and the Actions screen it came from, back to the screen the flow started on.
    private static func popFlow(_ state: inout InteractiveState) {
        pop(&state)
        switch state.screen {
        case .actions, .projectActions: pop(&state)
        default: break
        }
    }

    // MARK: Open-chat warning

    private static func handleConfirm(_ key: TerminalKey, _ confirmation: Confirmation,
                                      _ state: inout InteractiveState) -> [InteractiveEffect] {
        switch key {
        case .up: move(-1, &state)
        case .down: move(1, &state)
        case .enter: return confirm(state.selection, confirmation, &state)
        case .character(let character):
            if let digit = character.wholeNumberValue, character.isASCII, digit >= 1 {
                return confirm(digit - 1, confirmation, &state)
            }
        case .escape: pop(&state)
        default: break
        }
        return []
    }

    /// Without tmux choice 0 continues anyway and the last cancels; in Workdeck's tmux choice 0 attaches to the
    /// session the chat runs in, and continuing anyway starts a separate one.
    private static func confirm(_ index: Int, _ confirmation: Confirmation, _ state: inout InteractiveState) -> [InteractiveEffect] {
        let choices = DialogScreens.confirmChoices(inTmux: confirmation.inTmux)
        guard choices.indices.contains(index) else { return [] }
        pop(&state)
        if let name = confirmation.tmuxName {
            if index == 0 { return [.attach(name)] }
            guard index == 1 else { return [] }
        } else {
            guard index == 0 else { return [] }
        }
        return ContinueFlow.launch(confirmation.chat, target: confirmation.target, state: &state)
    }

    // MARK: Without tmux

    /// A box of `count` choices: ↑↓, a digit or ⏎ chooses, Esc cancels. The box closes first, then `choose` runs.
    static func handleChoice(_ key: TerminalKey, count: Int, _ state: inout InteractiveState,
                             _ choose: (Int, inout InteractiveState) -> [InteractiveEffect]) -> [InteractiveEffect] {
        var index: Int?
        switch key {
        case .up: move(-1, &state)
        case .down: move(1, &state)
        case .enter: index = state.selection
        case .character(let character):
            if let digit = character.wholeNumberValue, character.isASCII, digit >= 1 { index = digit - 1 }
        case .escape: pop(&state)
        default: break
        }
        guard let index, index < count else { return [] }
        pop(&state)
        return choose(index, &state)
    }

    // MARK: Closed-Lid Mode

    /// ⏎ turns it on, or asks before turning it off (spec §5.8); nothing while the helper is not ready to turn it on.
    /// A remembered choice that is on while the helper is not ready still shows its approval or unavailable text and
    /// still offers turning off, as the app's switch does.
    private static func handleLid(_ key: TerminalKey, _ state: inout InteractiveState) -> [InteractiveEffect] {
        guard key == .enter else { return handleOther(key, &state) }
        guard let view = state.data.lid else { return [] }
        if view.isOn {
            push(.confirmLidOff, &state)
        } else if view.canTurnOn {
            return [.setLid(true)]
        }
        return []
    }

    // MARK: Settings

    /// ⏎ changes the selected row (settings spec §5.2): the switches flip at once, the battery floor opens its box,
    /// Fetch usage asks before it turns on, and the tmux switch does nothing without tmux, as the window's disabled
    /// one. An extra account opens its actions (main has none), `+ Add account…` the name box (§5.4). Nothing while
    /// the app is asked or cannot be reached.
    private static func handleSettings(_ key: TerminalKey, _ state: inout InteractiveState) -> [InteractiveEffect] {
        guard key == .enter else { return handleOther(key, &state) }
        guard let report = state.data.settings?.report, let row = SettingsScreen.selectedRow(state) else { return [] }
        switch row {
        case .launchAtLogin:
            return change(.launchAtLogin, to: .bool(!report.launchAtLogin), &state)
        case .batteryFloor:
            push(.batteryFloor, &state)
            state.selection = BatteryFloor.options.firstIndex(of: report.batteryFloor) ?? 0
        case .fetchUsage:
            if report.fetchUsage { return change(.fetchUsage, to: .bool(false), &state) }
            push(.fetchUsageWarning, &state)
        case .tmuxChats:
            guard TmuxSettingText.isEnabled(tmuxAvailable: report.tmuxInstalled) else { return [] }
            return change(.tmuxChats, to: .bool(!report.tmuxChats), &state)
        case .statusLine:
            return review(.statusLine, connected: report.statusLine.connected, &state)
        case .claudeHooks:
            return review(.claudeHooks, connected: report.claudeHooks.connected, &state)
        case .codexHooks:
            return review(.codexHooks, connected: report.codexHooks.connected, &state)
        case .account(let name):
            guard !AccountScreens.actions(for: name, report: report).isEmpty else { return [] }
            push(.accountActions(name), &state)
        case .addAccount:
            push(.addAccount, &state)
        case .helper, .version:
            break
        }
        return []
    }

    /// An account's actions: Sign In goes back to `/settings` and runs `claude` for it, Turn off and Turn on go back to
    /// `/settings` and ask the app, Remove… asks first.
    private static func handleAccountActions(_ key: TerminalKey, _ name: String,
                                             _ state: inout InteractiveState) -> [InteractiveEffect] {
        let actions = AccountScreens.actions(for: name, report: state.data.settings?.report)
        switch key {
        case .up: move(-1, &state)
        case .down: move(1, &state)
        case .escape, .left: pop(&state)
        case .enter:
            guard actions.indices.contains(state.selection) else { break }
            switch actions[state.selection] {
            case .signIn:
                pop(&state)
                state.settingsNote = nil
                state.isLaunching = true
                return [.signIn(name)]
            case .turnOff:
                // The last account on stays on: the note under the action says why, and nothing is sent.
                guard !AccountScreens.isLastOn(name, report: state.data.settings?.report) else { break }
                // Back on `/settings`, where the app's answer, a refusal or an unreachable app shows.
                pop(&state)
                state.settingsNote = nil
                return [.setAccountPower(name, false)]
            case .turnOn:
                pop(&state)
                state.settingsNote = nil
                return [.setAccountPower(name, true)]
            case .remove:
                push(.confirmRemove(name), &state)
            }
        default: break
        }
        return []
    }

    /// The name box: typing and ⌫ change the name in `filter`, ⏎ adds it when the window would (its message shows
    /// otherwise), Esc cancels. The box stays until the app has added it, so a refusal is said in it.
    private static func handleAddAccount(_ key: TerminalKey, _ state: inout InteractiveState) -> [InteractiveEffect] {
        switch key {
        case .escape: pop(&state)
        case .backspace:
            if !state.filter.isEmpty { state.filter.removeLast() }
        case .character(let character):
            state.filter.append(character)
        case .enter:
            let name = state.filter
            guard AccountScreens.canAdd(name, report: state.data.settings?.report) else { return [] }
            state.settingsNote = nil
            // A sign-in may follow: `claude` takes the terminal then.
            state.isLaunching = true
            return [.addAccount(name)]
        default: break
        }
        return []
    }

    /// ⏎ on a connection row asks the app for the diff of Connect, or of Disconnect when it is connected.
    private static func review(_ kind: LinkReviewKind, connected: Bool, _ state: inout InteractiveState) -> [InteractiveEffect] {
        state.settingsNote = nil
        return [.review(kind, connected ? .disconnect : .connect)]
    }

    /// The diff: ⏎ asks the question, Esc cancels, PgUp and PgDn move a page with ↑↓ moving a row.
    private static func handleReview(_ key: TerminalKey, _ state: inout InteractiveState) -> [InteractiveEffect] {
        guard case .review(let review) = state.screen else { return [] }
        switch key {
        case .enter: push(.confirmReview(review), &state)
        case .pageUp: move(-pageSize(state), &state)
        case .pageDown: move(pageSize(state), &state)
        default: return handleOther(key, &state)
        }
        return []
    }

    /// A change asked of the app; the last one's note goes.
    private static func change(_ setting: LinkSetting, to value: LinkValue, _ state: inout InteractiveState) -> [InteractiveEffect] {
        state.settingsNote = nil
        return [.setSetting(setting, value)]
    }

    // MARK: New chat

    private static func handleNewChat(_ key: TerminalKey, _ state: inout InteractiveState) -> [InteractiveEffect] {
        guard key == .enter else { return handleOther(key, &state) }
        let rows = NewChatScreen.rows(state)
        guard rows.indices.contains(state.selection) else { return [] }
        return startNewChat(in: rows[state.selection].group, defaultAccount: rows[state.selection].defaultAccount, &state)
    }

    // MARK: Chats

    private static func selectFirstChat(_ state: inout InteractiveState) {
        let rows = ChatsScreen.rows(state, now: state.now)
        state.selection = rows.firstIndex { if case .chat = $0 { true } else { false } } ?? 0
    }

    /// After the filters changed: the selected row stays while they still show it, otherwise the first chat is.
    private static func reselectChats(_ key: String?, _ state: inout InteractiveState) {
        if let key, ChatsScreen.rows(state, now: state.now).contains(where: { $0.key == key }) {
            select(key, fallback: 0, &state)
        } else {
            selectFirstChat(&state)
        }
    }

    private static func handleChats(_ key: TerminalKey, _ state: inout InteractiveState) -> [InteractiveEffect] {
        let rows = ChatsScreen.rows(state, now: state.now)
        let row = rows.indices.contains(state.selection) ? rows[state.selection] : nil
        let kept = selectedKey(state)
        switch key {
        case .up: move(-1, &state)
        case .down: move(1, &state)
        case .pageUp: move(-pageSize(state), &state)
        case .pageDown: move(pageSize(state), &state)
        case .enter:
            switch row {
            case .header(let group, let account): return startNewChat(in: group, defaultAccount: account, &state)
            case .chat(let chat): return open(chat, &state)
            case nil: break
            }
        case .tab:
            guard case .chat(let chat) = row else { break }
            push(.accountPicker(AccountPicker(purpose: .continueChat(chat), choices: state.data.enabledInstances.map(\.name))), &state)
        case .right:
            switch row {
            case .chat(let chat): push(.actions(chat), &state)
            // The window shows its picker only with more than one account.
            case .header(let group, _) where state.data.enabledInstances.count > 1: push(.projectActions(group.id), &state)
            default: break
            }
        case .shiftTab:
            let names = state.data.enabledInstances.map(\.name)
            if let account = state.chatsAccount {
                state.chatsAccount = names.firstIndex(of: account).flatMap { names.indices.contains($0 + 1) ? names[$0 + 1] : nil }
            } else {
                state.chatsAccount = names.first
            }
            reselectChats(kept, &state)
        case .controlA:
            state.chatsAll.toggle()
            reselectChats(kept, &state)
        case .escape:
            if state.filter.isEmpty {
                pop(&state)
            } else {
                state.filter = ""
                reselectChats(kept, &state)
            }
        case .backspace:
            if !state.filter.isEmpty {
                state.filter.removeLast()
                reselectChats(kept, &state)
            }
        case .character("/") where state.filter.isEmpty:
            openCommandMenu(&state)
        case .character(let character):
            state.filter.append(character)
            reselectChats(kept, &state)
        default: break
        }
        return []
    }

    /// ⏎ on a project header (spec §5.4): a new chat in its folder, with the Default Account or after asking.
    private static func startNewChat(in group: ChatGroup, defaultAccount: String?,
                                     _ state: inout InteractiveState) -> [InteractiveEffect] {
        guard let folder = ChatGroups.folder(of: group) else {
            state.message = StyledLine("This project's folder no longer exists.", .error)
            return []
        }
        if let defaultAccount {
            return ContinueFlow.launchNew(in: folder, project: group.title, account: defaultAccount, state: &state)
        }
        push(.accountPicker(AccountPicker(purpose: .newChat(folder, group.title), choices: state.data.enabledInstances.map(\.name))), &state)
        return []
    }

    // MARK: Chat actions

    private static func handleActions(_ key: TerminalKey, _ chat: ChatSummary,
                                      _ state: inout InteractiveState) -> [InteractiveEffect] {
        let items = ActionsScreen.items(for: chat, in: state.data)
        switch key {
        case .up: move(-1, &state)
        case .down: move(1, &state)
        case .escape, .left: pop(&state)
        case .enter:
            guard items.indices.contains(state.selection) else { break }
            let item = items[state.selection]
            if item.kind == .end {
                if let end = state.data.end(ofChat: chat.id) { askToEnd(ChatEndQuestion(chat: chat, end: end), &state) }
                break
            }
            let purpose: AccountPicker.Purpose? = switch item.kind {
            case .continueWith: .continueChat(chat)
            case .linkInto: .link(chat)
            case .unlinkFrom: .unlink(chat)
            // Only a project's actions has it (`handleProjectActions`).
            case .defaultAccount: nil
            case .end: nil
            }
            if let purpose { push(.accountPicker(AccountPicker(purpose: purpose, choices: item.choices)), &state) }
        default: break
        }
        return []
    }

    /// ⏎ pressed by habit ends nothing: Cancel is picked first.
    static func askToEnd(_ question: ChatEndQuestion, _ state: inout InteractiveState) {
        push(.confirmEnd(question), &state)
        state.selection = DialogScreens.endChoices.count - 1
    }

    // MARK: Project actions

    private static func handleProjectActions(_ key: TerminalKey, _ project: String,
                                             _ state: inout InteractiveState) -> [InteractiveEffect] {
        switch key {
        case .up: move(-1, &state)
        case .down: move(1, &state)
        case .escape, .left: pop(&state)
        case .enter:
            let names = ["None"] + state.data.enabledInstances.map(\.name)
            push(.accountPicker(AccountPicker(purpose: .defaultAccount(project), choices: names)), &state)
        default: break
        }
        return []
    }

    // MARK: Other screens

    /// Screens whose typing filters their list.
    private static func filters(_ screen: Screen) -> Bool {
        screen == .chats || screen == .newChat
    }

    /// Navigation every other screen shares.
    static func handleOther(_ key: TerminalKey, _ state: inout InteractiveState) -> [InteractiveEffect] {
        let screen = state.screen
        switch key {
        case .up: move(-1, &state)
        case .down: move(1, &state)
        case .pageUp where [.newChat, .limits, .help].contains(screen): move(-pageSize(state), &state)
        case .pageDown where [.newChat, .limits, .help].contains(screen): move(pageSize(state), &state)
        case .escape:
            if filters(screen), !state.filter.isEmpty {
                state.filter = ""
                state.selection = 0
            } else {
                pop(&state)
            }
        case .backspace:
            if filters(screen), !state.filter.isEmpty {
                state.filter.removeLast()
                state.selection = 0
            }
        case .character("/") where state.filter.isEmpty && [.chats, .limits, .help, .newChat, .lid, .settings, .macs].contains(screen):
            openCommandMenu(&state)
        case .character(let character) where filters(screen):
            state.filter.append(character)
            state.selection = 0
        default: break
        }
        return []
    }
}
