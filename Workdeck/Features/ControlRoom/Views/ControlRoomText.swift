import Foundation

/// Control Room's copy and the pure text rules its views follow (control room spec §4, §5). Titles and words pass
/// through here for display only.
nonisolated enum ControlRoomText {
    static let title = "Control Room"
    /// The pane picker's section titles and the title of a chat that has none yet (part 2 spec §7).
    static let pickerWaitingOffScreen = "WAITING FOR YOU, NOT ON SCREEN"
    static let pickerOffScreen = "NOT ON SCREEN"
    static let pickerPast = "PAST CHATS · CONTINUE HERE"
    static let pickerOnScreen = "ON SCREEN · SWAPS PLACES"
    static let pickerNewChat = "new chat"
    /// Under it in the list, and in its feed.
    static let noMessageYet = "No message yet"
    /// The pane picker's search field (0G); it matches the repository and the title.
    static let pickerFind = "Find a chat"
    static let pickerNoMatch = "No chat matches"
    /// At the picker's foot, trailing: its keys.
    static let pickerKeys = "↑↓ ⏎ · esc"
    /// The picker's past chats (past chats spec §3): one without a title, and the line under them.
    static let pastChatUntitled = "Untitled chat"
    static func pastChatTitle(_ title: String?) -> String {
        let title = oneLine(title ?? "")
        return title.isEmpty ? pastChatUntitled : title
    }
    static let pastChatsReading = "Reading past chats…"
    static func pastChatsMore(_ count: Int, isSearching: Bool) -> String? {
        if count == 0 { return nil }
        if isSearching { return "More match: keep typing" }
        return count == 1 ? "1 older one: type to find it" : "\(count) older ones: type to find one"
    }
    /// At the end of a past chat's row: "work · 40 min", "work · limit", or only its age.
    static func pastChatNote(_ row: PastChatRow, namesAccount: Bool, now: Date, calendar: Calendar = .current) -> String {
        let age = Self.age(row.lastChange, now: now, calendar: calendar)
        return namesAccount ? "\(row.account) · \(row.isAtLimit ? limitMark : age)" : age
    }
    /// A chat that ended goes on (past chats spec §3): its row's action and its bar's button, and the bar's second line, "Goes
    /// on in pane 4, on work"; `pane` counts from 0, and none is Terminal.
    static let continueEnded = "Continue"
    static func endedNote(pane: Int?, account: String?) -> String {
        "Goes on in " + (pane.map { "pane \($0 + 1)" } ?? "Terminal") + (account.map { ", on \($0)" } ?? "")
    }
    static let everyone = "Everyone"
    static let ended = "Ended"
    static let needsYou = "Needs you"
    static let needsYouHelp = "Only the chats waiting for you"
    static let noAgents = "No agents are running."
    /// The chats that started before the session hooks (other Macs clarity spec §3); `nil` without any.
    static func unseenChats(_ count: Int) -> String? {
        switch count {
        case ...0: nil
        case 1: "1 chat started before the session hooks. Quit it and continue it to see it here."
        default: "\(count) chats started before the session hooks. Quit them and continue them to see them here."
        }
    }
    static let emptyFeed = "Nothing in the last 7 days."
    /// The feed with "Needs you" on when nothing waits.
    static let nothingWaiting = "No agent is waiting for you."
    static let open = "Open"
    static let you = "You"
    /// The capsule in a chat's header that returns to Everyone.
    static let all = "All"
    static let showMore = "Show more"
    static let showLess = "Show less"
    /// After the capsules of a question that takes several of its options.
    static let chooseAny = "Choose any"
    static let inTmux = "In Workdeck's tmux"
    /// Why a chat of another Mac cannot have a pane.
    static func notInTmux(on mac: String) -> String { "Not in Workdeck's tmux on \(mac), so it can't be opened here." }
    /// The same where this Mac has no tmux.
    static let needsTmuxHere = "To open it here, this Mac needs tmux."
    static let collapseSidebar = "Collapse Sidebar"
    static let expandSidebar = "Expand Sidebar"
    /// A terminal pane's context menu, with the system's own titles.
    static let copy = "Copy"
    static let paste = "Paste"
    /// The terminal grid (part 2 spec §4, §5, §11).
    static let terminals = "Terminals"
    /// The layout switch (pane sizes spec §5): what VoiceOver calls it, its `+`, also when there are three own grids, and
    /// the menu of an own grid.
    static let layout = "Layout"
    static let newGrid = "New grid"
    static let newGridLimit = "Delete a grid first"
    static let editGrid = "Edit"
    static let deleteGrid = "Delete"
    /// The card that builds a grid (pane sizes spec §6), and what VoiceOver calls its buttons.
    static let editGridTitle = "Edit grid"
    static let ownGridMadeOf = "Made of"
    static let ownGridColumns = "Columns"
    static let ownGridRows = "Rows"
    static let ownGridSave = "Save"
    static let ownGridAddRow = "+ Row"
    static func ownGridPane(_ number: Int) -> String { "Pane \(number)" }
    static func ownGridLine(_ axis: ControlRoomGridShape.Axis, _ number: Int) -> String { axis == .columns ? "Column \(number)" : "Row \(number)" }
    static func ownGridStep(_ axis: ControlRoomGridShape.Axis, line: Int, adds: Bool) -> String {
        "\(ownGridLine(axis, line)), one pane \(adds ? "more" : "less")"
    }
    static func ownGridAddLine(_ axis: ControlRoomGridShape.Axis) -> String { axis == .columns ? "One column more" : "One row more" }
    /// Under the grid being built: "3 of 6 panes · 1 chat leaves the screen and keeps running".
    static func ownGridNote(panes: Int, leaving: Int) -> String {
        let count = "\(panes) of \(ControlRoomGridShape.paneLimits.upperBound) panes"
        guard leaving > 0 else { return count }
        return count + (leaving == 1 ? " · 1 chat leaves the screen and keeps running" : " · \(leaving) chats leave the screen and keep running")
    }
    static let paneEmpty = "Empty"
    static let paneKeptEmpty = "Kept empty"
    /// An empty pane kept for a chat that is being continued.
    static let paneContinuing = "Continuing…"
    /// The × in a pane's header and the card it may raise (pane close spec, close dialog spec): the reason, then what
    /// ending does, then the footnote.
    static let paneCloseHelp = "End this chat"
    /// × on a pane of another Mac's chat.
    static func paneCloseHelp(on mac: String) -> String { "Close here. The chat goes on on \(mac)." }
    static let paneCloseTitle = "End this chat?"
    static let paneCloseConfirm = "End Chat"
    static let paneCloseCancel = "Cancel"
    /// When tmux did not end the chat (not when it was gone already).
    static let paneCloseFailed = "Workdeck could not end this chat."
    static let paneCloseFailedOK = "OK"
    /// Over the reason a chat that ended did not go on (past chats spec §3).
    static let notContinued = "The chat could not be continued"
    /// The card's footnote, under the chat it ends (0H).
    static let paneCloseFootnote = "You can continue it later, here or from Chats."
    /// The card's message under its title (0H): the reason's sentence and what ending does.
    static func paneCloseCardMessage(_ reason: ControlRoomPaneClose.Reason) -> String {
        paneCloseLead(reason) + " Ending it stops the agent and closes its terminal."
    }
    private static func paneCloseLead(_ reason: ControlRoomPaneClose.Reason) -> String {
        switch reason {
        case .working: "The agent is working."
        case .waitingForYou: "The chat is waiting for your answer."
        case .draft: "Text you typed in it has not been sent."
        case .unreadable: "Workdeck could not read its screen."
        case .sharedTerminal: "Another program runs in its terminal too."
        case .stoppedAtLimit: "The agent stopped at its plan limit."
        }
    }
    /// The whole message, the footnote included, as VoiceOver reads the card's.
    static func paneCloseMessage(_ reason: ControlRoomPaneClose.Reason) -> String {
        paneCloseCardMessage(reason) + " " + paneCloseFootnote
    }
    /// The setup card's introduction on first run (dialogs spec §6, 0E), from top to bottom.
    static let welcomeNew = "New in Workdeck"
    static let welcomeSubtitle = "Every agent in one window."
    static let welcomeChat = "One chat for all agents"
    static let welcomeChatNote = "See what every chat did, answer questions and permission prompts without switching."
    static let welcomeGrid = "Terminals side by side"
    static let welcomeGridNote = "Live chats in a grid, the ones waiting for you first."
    static let welcomeRuns = "Tests on your fastest Mac"
    static let welcomeRunsNote = "Agents send heavy runs to a free Mac and get the result back."
    static let welcomeMac = "This Mac"
    static let welcomePrivacy = "Workdeck keeps no copy of your messages or the agents' answers; it types into their terminals and shows what they print and what their own files hold."
    static let welcomeOpen = "Open Control Room"

    /// "9 chats found in 5 repositories"; `nil` while the kept days are read.
    static func welcomeFound(_ found: FoundChats?) -> String {
        guard let found else { return "Looking for chats…" }
        guard found.chats > 0 else { return "No chats yet. Start one with ⌘N." }
        return "\(chatCount(found.chats)) found in \(found.repositories == 1 ? "1 repository" : "\(found.repositories) repositories")"
    }

    /// The setup card (other Macs clarity spec §6, 0Y) and the line under the list.
    static let setupTitle = "Set up Control Room"
    static func setupLeft(_ left: Int, of rows: Int, isAllSet: Bool = false) -> String {
        (isAllSet ? "All set." : "\(left) of \(rows) left.") + " It checks again as you come back to this window."
    }
    static let setupChats = "Chats on this Mac"
    static let setupOthers = "See this Mac from your others"
    static let setupAgain = "Open it any time: Settings → General, or the line under the list."
    static let setupDone = "Done"
    static let setupOpen = "Set up"
    static let setupHide = "Hide"

    static func setupName(_ item: SetupItem) -> String {
        switch item {
        case let .hooks(account): "Claude Code · \(account)"
        case .codexHooks: "Codex"
        case .tmux: "tmux"
        case .remoteLogin: "Remote Login"
        case .launchAtLogin: "Launch at login"
        }
    }

    /// `userName` is this Mac's; `isRemoteLoginOn` counts when it is not known whether that user may sign in.
    static func setupNote(_ row: SetupRow, userName: String = "", isRemoteLoginOn: Bool = false) -> String {
        switch (row.item, row.step) {
        case (.hooks, .done), (.codexHooks, .done): "Session hooks are on"
        case (.hooks, .connect), (.codexHooks, .connect): "Session hooks are off: its chats do not show anywhere"
        case (.tmux, .installTmux): "Not installed. Terminals, answering and other Macs need it"
        case (.tmux, .needsBrew): "Needs Homebrew, a free installer for tools like this. Install it from brew.sh, then come back"
        case (.tmux, .installing), (.tmux, .stillInstalling): "Installing in Terminal: \(setupInstallCommand)"
        case (.tmux, .turnOn): "Installed. Run chats in it"
        case (.tmux, .done): "Chats run in it"
        case (.remoteLogin, .openSharing(notAllowed: false)): "Off. Other Macs connect through it"
        case (.remoteLogin, .openSharing(notAllowed: true)): "On, but \(userName) is not among those it lets in"
        case (.remoteLogin, .done): "On, and \(userName) may sign in"
        case (.remoteLogin, _) where isRemoteLoginOn: "On. Whether \(userName) may sign in is not known"
        case (.launchAtLogin, .done): "On, so this Mac is back after a restart"
        case (.launchAtLogin, .turnOn): "Off, so after a restart this Mac is offline for them until Workdeck is opened"
        default: "Not known yet"
        }
    }
    static let setupInstallCommand = "brew install tmux"
    static let setupTerminalFailed = "Terminal could not be opened."

    /// `nil` for a row without one.
    static func setupButton(_ step: SetupStep) -> String? {
        switch step {
        case .done, .unknown: nil
        case .connect: "Connect"
        case .installTmux: "Install tmux"
        case .needsBrew: "Open brew.sh"
        case .installing: "Show"
        case .stillInstalling: addMacTryAgain
        case .turnOn: "Turn On"
        case .openSharing: "Open Settings"
        }
    }

    /// VoiceOver's value of a row.
    static func setupState(_ step: SetupStep) -> String {
        switch step {
        case .done: "done"
        case .unknown: "not known"
        default: "not done"
        }
    }

    static func setupLine(_ row: SetupRow) -> String {
        switch (row.item, row.step) {
        case (.hooks, _), (.codexHooks, _): "Session hooks are off"
        case (.tmux, .turnOn): "Chats do not run in tmux"
        case (.tmux, _): "tmux is not installed"
        case (.remoteLogin, .openSharing(notAllowed: true)): "Remote Login does not let you in"
        case (.remoteLogin, _): "Remote Login is off"
        case (.launchAtLogin, _): "Launch at login is off"
        }
    }

    /// The New chat card (dialogs spec §4), and its ways in: "New chat here" in an empty pane and in the picker, the `+` of
    /// a repository's header.
    static let newChatTitle = "New chat"
    static let newChatWays = "⌘N · or + under a repository"
    static let newChatHere = "New chat here"
    static let newChatProject = "Project"
    static let newChatFind = "Find a project"
    static let newChatNoMatch = "No project matches."
    static let newChatNoProjects = "No projects yet."
    static let newChatReading = "Reading projects…"
    /// In place of the footer's sentence while Start waits for git or the project's Default Account.
    static let newChatReadingProject = "Reading the project…"
    static let newChatChooseFolder = "Choose a folder"
    /// The folder panel's button and the line over its files.
    static let newChatUseFolder = "Use Folder"
    static let newChatWhichFolder = "Where should the agent work?"
    static let newChatMac = "Mac"
    static let newChatOtherMacs = "Other Macs"
    static let newChatComingSoon = "Coming soon"
    static let newChatAgent = "Agent"
    static let newChatAccount = "Account"
    static let newChatWorksIn = "Works in"
    static let newChatFolder = "Project folder"
    static let newChatWorktree = "Worktree"
    static let newChatWorktreeNote = "on another branch, with files of its own"
    static let newChatUseWorktree = "Use a worktree"
    static let newChatBranch = "Branch"
    /// The new branch's field, for VoiceOver.
    static let newChatBranchName = "Name of the new branch"
    static let newChatFrom = "from"
    /// The two buttons over the list of branches, for VoiceOver before what is picked, and that list.
    static let newChatBaseLabel = "Where the new branch starts"
    static let newChatFindBranch = "Find a branch"
    static let newChatNewBranch = "New branch"
    static let newChatBranches = "Branches you have"
    static let newChatNoBranchMatch = "No branch matches."
    static let newChatBranchesNotRead = "Workdeck could not read the branches."
    static let newChatFirstMessage = "First message"
    static let newChatMessageHint = "What should it do? (optional)"
    static let newChatStart = "Start chat"
    static let newChatStarting = "Starting"
    /// The main button's key on a card with fields.
    static let confirmKey = "⌘↩"

    /// A repository's `+`: its help and its name for VoiceOver.
    static func newChat(in project: String) -> String {
        "New chat in \(project)"
    }

    /// Under this Mac's name, with its live chats.
    static func newChatThisMac(chats: Int) -> String {
        "this Mac · " + chatCount(chats)
    }

    /// Under "Project folder", the branch as code; git's own words off a branch, where `branch` is `nil`.
    static func newChatFolderNote(on branch: String?) -> AttributedString {
        var name = AttributedString(branch ?? "a detached HEAD")
        if branch != nil { name.inlinePresentationIntent = .code }
        return AttributedString("on ") + name + AttributedString(", the files as they are")
    }

    /// After "from": where a new branch starts, as `newChatFolderNote` has it.
    static func newChatBase(_ branch: String?) -> String {
        branch ?? "detached HEAD"
    }

    /// Under an account's name: how much of its limits is used and, unless it has the most left, when that resets:
    /// "62% · resets 1 h 20", the weekday from a day on. Only a stopped account reads 100 %.
    static func accountUse(_ account: AccountChoice, now: Date, calendar: Calendar = .current) -> String {
        guard account.isSignedIn else { return "not signed in" }
        guard let percent = account.usedPercent else { return "limits not known" }
        let used = usedShare(percent)
        if account.isMostLeft { return used + " · most left" }
        guard let resetsAt = account.resetsAt else { return used }
        return used + " · resets " + (timeLeft(until: resetsAt, now: now) ?? LimitsText.formatted(resetsAt, "EEE", calendar: calendar))
    }

    /// How much of its limits an account used: "100%" only once it is stopped.
    static func usedShare(_ percent: Double) -> String {
        "\(percent >= AccountChoice.fullPercent ? 100 : min(99, Int(percent.rounded())))%"
    }

    /// "25 min", "2 h", "1 h 20"; `nil` from a day on.
    private static func timeLeft(until date: Date, now: Date) -> String? {
        let remaining = date.timeIntervalSince(now)
        guard remaining < 24 * 60 * 60 else { return nil }
        let minutes = max(1, Int((remaining / 60).rounded(.up)))
        if minutes < 60 { return "\(minutes) min" }
        if minutes % 60 == 0 { return "\(minutes / 60) h" }
        return "\(minutes / 60) h " + (minutes % 60 < 10 ? "0" : "") + "\(minutes % 60)"
    }

    static let newChatCodexAccount = "Codex uses its own sign-in"
    static let newChatCodexOff = "off in Settings"
    static let newChatCodexNotInstalled = "not installed"
    static let newChatBranchesUnread = "Git could not read this repository's branches."

    /// The card's footer: the pane the chat opens in, and the chat that gives way.
    static func newChatFooter(_ pane: NewChatPane?) -> String {
        guard let pane else { return "Opens in Terminal." }
        guard let replaced = pane.replaces else { return "Opens in pane \(pane.number)." }
        return "Opens in pane \(pane.number) (replaces \(replaced), which keeps running)."
    }

    /// In place of `newChatFooter` while git still checks out the chat's worktree.
    static func newChatCheckout(_ pane: NewChatPane?) -> String {
        "Still checking out the worktree. Closing the window lets it finish; the chat then starts in "
            + (pane.map { "pane \($0.number)." } ?? "Terminal.")
    }

    /// Other live chats work in the `place` picked, "folder" or "worktree": one by its title, several by their number;
    /// `nil` when none does.
    static func newChatShared(_ titles: [String?], in place: String) -> String? {
        guard let title = titles.first else { return nil }
        guard titles.count == 1 else { return "\(chatCount(titles.count)) work in this \(place) too: they would change the same files." }
        let name = chatName(title)
        return "\(name == pickerNewChat ? "A new chat" : name) works in this \(place) too: both would change the same files."
    }

    /// Under a new branch; `branch` is `nil` on a detached `HEAD`. Uncommitted changes are the current branch's.
    static func newChatBranchStart(from branch: String?, isCurrent: Bool) -> String {
        "Starts from \(branch.map { "\($0)'s" } ?? "the") last commit." + (isCurrent ? " Uncommitted changes stay in the project folder." : "")
    }

    /// Under a new branch, for a typed name.
    static func newChatBranchExists(_ branch: String) -> String {
        "\(branch) exists already. Pick it in the list to work on it."
    }

    /// Under a branch that exists.
    static let newChatMakesWorktree = "Workdeck makes a worktree for this branch."
    static let newChatOpensWorktree = "This branch already has a worktree: the chat opens there."

    /// A branch's line in the list: git has it checked out in one place only, so none of these three can be picked.
    static let newChatBranchHere = "open in the project folder"
    static let newChatBranchInMain = "open in the repository's main folder"
    static let newChatBranchMissing = "its worktree is missing"
    /// Where a new branch starts at first.
    static let newChatBranchCurrent = "current"

    /// `age` is its last commit's.
    static func newChatBranchWorktree(_ age: String) -> String {
        "has a worktree · " + age
    }

    /// A chat at its account's plan limit (dialogs spec §5): the word in its pane's header and in its row, and what opens
    /// the card.
    static let limitMark = "limit"
    /// What a chat its limit stopped reads as once the limit is over, until its next event.
    static let stoppedAfterLimit = "stopped"
    static let limitContinue = "Continue with another account"

    /// Its row's line: "limit · resets 21:40".
    static func limitLine(_ limit: ChatLimit, now: Date, calendar: Calendar = .current) -> String {
        guard let resetsAt = limit.resetsAt, resetsAt > now else { return limitMark }
        return limitMark + " · " + LimitsText.resetClockText(resetsAt, now: now, calendar: calendar)
    }

    /// The card's title and the row in the chat's own feed.
    static func limitReached(_ limit: ChatLimit) -> String {
        let window = switch limit.window {
        case .fiveHour: "5-hour "
        case .sevenDay: "weekly "
        case nil: ""
        }
        return "\(limit.account) reached its \(window)limit"
    }

    /// How a chat's limit ended while its card is open.
    enum LimitEnding: Equatable, Sendable {
        /// Its reset passed.
        case reset
        /// Before that: the account works past it, or was not at it.
        case lifted
    }

    /// After the chat's name under the title: what it does at its limit, and when that resets or how it ended. Once it is
    /// over an idle chat is at nothing any more.
    static func limitMessage(
        _ limit: ChatLimit, of chat: ChatToMove, ending: LimitEnding?, now: Date, calendar: Calendar = .current
    ) -> String {
        let state: String? = if chat.isWaiting {
            "waits for your answer."
        } else if chat.isWorking {
            "is still working."
        } else if chat.isMidTask {
            "stopped mid-task."
        } else {
            ending == nil ? "is at its limit." : nil
        }
        let reset = switch ending {
        case nil: limitReset(limit.resetsAt, now: now, calendar: calendar)
        case .reset?: "The limit has reset."
        case .lifted?: "\(limit.account) can work again."
        }
        return " " + [state ?? "·", reset].compactMap(\.self).joined(separator: " ")
    }

    /// "The limit resets at 21:40 (in 1 h 20 min)."; `nil` when that is not known.
    static func limitReset(_ resetsAt: Date?, now: Date, calendar: Calendar = .current) -> String? {
        guard let resetsAt else { return nil }
        guard resetsAt > now else { return "The limit has reset." }
        let time = LimitsText.formatted(resetsAt, "HH:mm", calendar: calendar)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: now)
        let day = if calendar.isDate(resetsAt, inSameDayAs: now) {
            ""
        } else if let tomorrow, calendar.isDate(resetsAt, inSameDayAs: tomorrow) {
            "tomorrow "
        } else {
            "on \(LimitsText.formatted(resetsAt, "EEEE", calendar: calendar)) "
        }
        // One piece, so no line ends in "1 h".
        let left = timeLeft(until: resetsAt, now: now)
            .map { " " + "(in \($0.contains("h ") ? $0 + " min" : $0))".replacingOccurrences(of: " ", with: "\u{A0}") } ?? ""
        return "The limit resets \(day)at \(time)\(left)."
    }

    static let limitAccounts = "Continue this chat with"

    /// Beside an account's name on the card: "most left · resets 23:05", "resets in 25 min".
    static func limitAccount(_ account: AccountChoice, isOwn: Bool, now: Date, calendar: Calendar = .current) -> String {
        guard account.isSignedIn else { return isOwn ? limitOwnAccount : "not signed in" }
        let lead = isOwn ? limitOwnAccount : account.isMostLeft ? "most left" : nil
        let reset = account.resetsAt.map { resetsAt in
            if resetsAt.timeIntervalSince(now) < 60 * 60, let left = timeLeft(until: resetsAt, now: now) {
                "resets in " + left
            } else {
                LimitsText.resetClockText(resetsAt, now: now, calendar: calendar)
            }
        }
        let parts = [lead, reset].compactMap(\.self)
        return parts.isEmpty ? "limits not known" : parts.joined(separator: " · ")
    }
    private static let limitOwnAccount = "the chat's own account"

    /// What Continue does, before and after the account's name; `isOwn`: `pane` shows the chat now.
    static func limitSteps(in pane: NewChatPane?, isOwn: Bool) -> (before: String, after: String) {
        let place = switch pane {
        case let pane? where isOwn: "in the same pane (\(pane.number))"
        case let pane?: "in pane \(pane.number)" + (pane.replaces.map { " (replaces \($0), which keeps running)" } ?? "")
        case nil: "in Terminal"
        }
        return (
            "Workdeck ends \(isOwn ? "this" : "its") terminal, links the chat into ",
            " and resumes it \(place). Its history stays; nothing is copied."
        )
    }

    /// What ends or is lost with the chat's terminal beside it, as × says it, but naming the chat: over the buttons "it"
    /// would be the account of the checkbox above.
    static func limitCaution(_ reason: ControlRoomPaneClose.Reason) -> String {
        switch reason {
        case .working: paneCloseLead(reason) + " Continuing stops it."
        case .waitingForYou: paneCloseLead(reason) + " Continuing drops the question."
        case .draft: "Text you typed in the chat's box has not been sent. Continuing loses it."
        case .unreadable: "Workdeck could not read the chat's screen. Text typed in it is lost."
        case .sharedTerminal: "Another program runs in the chat's terminal too. Continuing ends that too."
        // What the card is about: its title says it.
        case .stoppedAtLimit: paneCloseLead(reason)
        }
    }

    static func limitDefault(project: String, account: String) -> String {
        "Open \(project)'s new chats on \(account) from now on"
    }

    static let limitWait = "Wait for the reset"
    /// In its place once there is nothing to wait for.
    static let limitClose = "Close"
    static func limitContinue(on account: String?) -> String {
        account.map { "Continue on \($0)" } ?? "Continue"
    }
    /// The main button for VoiceOver while the chat moves.
    static let limitMoving = "Moving the chat"

    /// Why a chat cannot be continued on another account (dialogs spec §5), before anything changed: the first half of
    /// `limitSwitchError`.
    static let limitNoProcess = "Workdeck cannot tell which process runs this chat."
    static func limitRefusal(_ refusal: MoveRefusal) -> String {
        switch refusal {
        case .busy: "This chat is being closed or moved already."
        case .paneKept: "This chat's pane is kept for another chat that is starting."
        case .paneChanged: "This chat's pane changed just now."
        }
    }
    static let limitBeingOpened = "The Chats window is opening this chat."
    static let limitNoTranscript = "This chat's transcript was not found."
    static let limitNotInTmux = "This chat no longer runs in Workdeck's tmux."

    /// Why Continue did not move the chat from `account` to `target`, and what is true now. With a command to copy it ends
    /// in a colon: the command comes under it.
    static func limitSwitchError(_ error: SwitchError, from account: String, to target: String) -> String {
        switch error {
        case let .notLinked(reason):
            "\(reason) The chat was not moved to \(target)."
        case .notEnded:
            "Workdeck could not end this chat's terminal, so it stays on \(account)."
        case .stillRunning:
            "This chat's terminal is closed, but the chat still runs, so it was not started on \(target). Its history is safe. Once it has ended, continue it with:"
        case .notStarted:
            "This chat has ended on \(account), but could not be started on \(target). Its history is safe. Continue it with:"
        case .startUnknown:
            "This chat has ended on \(account), and Workdeck does not know whether it started on \(target). Its history is safe. Look in the Chats window before you continue it."
        }
    }

    /// The composer at the foot of the chat panel (part 3 spec §3): its placeholders, what `↑`'s help says while it is
    /// off, and the `@` picker's notes.
    static let composerChat = "Message this chat…"
    static let composerEveryone = "Message @all, or @chat…"
    static let composerAnswerFirst = "Answer the question above first"
    static let composerNotInTmux = "Not in Workdeck's tmux"
    static let composerEnded = "This chat ended"
    static let composerInstead = "Tell Claude what to do instead…"
    static let composerNeedsAddress = "Write @all or @chat"
    static let composerCommands = "Commands go to one chat at a time"
    /// `↑`'s help with `@all` while no chat runs in Workdeck's tmux (C29).
    static let composerNoChatsInTmux = "No chats in Workdeck's tmux"
    static let composerPickerWaits = "waits for you, won't get it"
    static let composerPickerNotInTmux = "not in Workdeck's tmux"
    /// The field's and `↑`'s names for VoiceOver, and the picker's.
    static let composerField = "Message"
    static let send = "Send"
    static let composerPicker = "Chats"
    /// Beside another Mac's badge in the picker (other Macs clarity spec §5).
    static let composerOthers = "Write to these in their terminal"

    /// What a sent bubble says (part 3 spec §4): the start of its `Not sent:` line.
    static let notSent = "Not sent:"

    /// Quick answers on a needs-you message (part 3 spec §5): the button that sends the marks, the line under a message
    /// whose answer could not go, and the link that shows the chat in the grid as Open does.
    static let submit = "Submit"
    static let answerFailed = "Couldn't answer from here — answer in the terminal"
    static let answerInTerminal = "Answer in the terminal"
    static let answerInTerminalHelp = "Show the chat in the grid"
    /// A question's last option, whose words are typed in a line under it (C41), and that line's placeholder.
    static let otherOption = "Other"
    static let otherPlaceholder = "Type something else…"
    /// A permission menu's choices as capsules (C38).
    static let permissionYes = "Yes"
    static let permissionNo = "No"
    /// Yes, and switch the chat to auto mode (Claude Code 2.1.352's choice).
    static let permissionAutoMode = "Yes + auto mode"

    /// The "don't ask again" choice with the rule it would save, on one line: "Always: git push *"; "Always" without one.
    /// The rule is screen text: invisible format marks in it (a direction override, a zero-width space) are left out, so
    /// it cannot be drawn in another order than the terminal's.
    static func permissionAlways(rule: String?) -> String {
        let visible = rule.map { String(String.UnicodeScalarView($0.unicodeScalars.filter { $0.properties.generalCategory != .format })) }
        let rule = visible.map(oneLine) ?? ""
        return rule.isEmpty ? "Always" : "Always: \(rule)"
    }

    /// Why a chat did not get a message, on the `Not sent:` line (spec §4, §6a).
    static func notSentReason(_ reason: NotSentReason) -> String {
        switch reason {
        case .waitingForYou: "waiting for you"
        case .notInTmux: "not in Workdeck's tmux"
        case .ended: "ended"
        case .couldNotBeReached: "could not be reached"
        case .busy: "busy in its terminal"
        case .somethingTyped: "something is typed in its terminal"
        }
    }

    /// Whom a message to `@all` went to, after `you → `: "@all · 4 chats", the chats it was tried in.
    static func sentToAll(_ count: Int) -> String {
        "@all · " + chatCount(count)
    }

    /// The same for VoiceOver: "all 4 chats".
    static func sentToAllSpoken(_ count: Int) -> String {
        "all " + chatCount(count)
    }

    /// "1 chat", "4 chats".
    static func chatCount(_ count: Int) -> String {
        count == 1 ? "1 chat" : "\(count) chats"
    }

    /// "1 waits"
    static func waitCount(_ count: Int) -> String {
        count == 1 ? "1 waits" : "\(count) wait"
    }

    /// A chat as the field's picker, its chips and the sent bubbles name it: its title on one line, else `new chat`.
    static func chatName(_ title: String?) -> String {
        let name = title.map(oneLine) ?? ""
        return name.isEmpty ? pickerNewChat : name
    }

    /// `@all`'s note in the picker (0K, C33): the chats it will be tried in, and apart those in Workdeck's tmux that
    /// wait for you: "3 chats · 1 waits for you"; "3 chats" when none waits. While other Macs are added, "3 chats on this Mac".
    static func composerAllReach(_ count: Int, waiting: Int, isOneOfMacs: Bool = false) -> String {
        let chats = chatCount(count) + (isOneOfMacs ? " on this Mac" : "")
        guard waiting > 0 else { return chats }
        return "\(chats) · \(waiting) \(waiting == 1 ? "waits" : "wait") for you"
    }

    /// A chip, "@all" or "@Review screen polish".
    static func composerChip(_ name: String) -> String {
        "@" + oneLine(name)
    }

    /// A chip's button and what VoiceOver reads for it: "Remove @all".
    static func composerRemoveChip(_ name: String) -> String {
        "Remove " + composerChip(name)
    }

    /// A picker line for VoiceOver: "@all, 3 chats · 1 waits for you", "Review screen polish, Workdeck · idle".
    static func composerEntrySpoken(_ entry: ComposerPickerEntry) -> String {
        "\(entry.address == .all ? composerChip(entry.name) : entry.name), \(entry.note)"
    }

    /// Another Mac's line for VoiceOver: "Tidy the queue, api-server, mini, Mac mini — sam.rivers".
    static func composerOtherSpoken(_ chat: ComposerOtherChat, on mac: ComposerOtherMac) -> String {
        "\(chat.name), \(chat.project), \(ControlRoomMacBadge.spoken(mac.name, mac.fullName))"
    }

    /// A pane's pin: its help and accessibility label (part 2b spec §3).
    static func pinHelp(isPinned: Bool) -> String {
        isPinned ? "Pinned: the grid keeps this pane as you set it. Click to unpin" : "Pin: keep this chat here"
    }

    static func pinLabel(isPinned: Bool, number: Int) -> String {
        isPinned ? "Unpin pane \(number)" : "Pin pane \(number)"
    }
    static let showAChat = "Show a chat"
    /// In a pane's header, where its chat's state was, once its session ended.
    static let paneEnded = "ended"
    static let paneDetached = "Detached — click to attach again"
    /// The same place while its Mac cannot be reached.
    static let paneOffline = "offline"
    static func paneConnecting(to mac: String) -> String { "Connecting to \(mac)…" }
    /// `since`: that Mac's last sign of life, when the pane shows a screen from then.
    static func paneOffline(_ mac: String, screenOf since: Date?, now: Date, calendar: Calendar = .current) -> String {
        guard let since else { return "\(mac) is offline." }
        let time = calendar.isDate(since, inSameDayAs: now) ? "at " + LimitsText.formatted(since, "HH:mm", calendar: calendar)
            : "from " + LimitsText.formatted(since, "MMM d", calendar: calendar)
        return "\(mac) is offline. This is its screen \(time)."
    }
    /// An empty pane's text while no chat runs in Workdeck's tmux.
    static let startInTmux = "Start chats in Workdeck's tmux: Settings → Run Terminal chats in tmux"
    static let zoom = "Zoom"
    static let unzoom = "Show All Panes"

    /// The pane picker's title (0G): "Show in pane 3".
    static func pickerTitle(number: Int) -> String {
        "Show in pane \(number)"
    }

    static let pickerNowEmpty = "now: empty"
    /// After the picker's title, the chat the pane shows now: "now: landing › Hero variants".
    static func pickerNow(project: String, title: String) -> String {
        "now: " + chat(project: project, title: title)
    }

    /// A chat named with its project: "landing › Hero variants".
    static func chat(project: String, title: String) -> String {
        "\(project) › \(title)"
    }

    // MARK: The Mac's load (load bar spec)

    static let loadProcessor = "Processor"
    static let loadMemory = "Memory"
    static let loadMostly = "Mostly"
    static let loadWhatRuns = "What runs"
    static let loadListTitle = "What loads this Mac"
    /// For VoiceOver, of "What runs".
    static let loadListOpen = "open"
    static let loadListClosed = "closed"
    static let loadOthers = "macOS and others"
    static let loadActivityMonitor = "Open Activity Monitor"
    static let loadUnknown = "–"

    static func loadPercent(_ share: Double?) -> String {
        share.map { "\(Int(($0 * 100).rounded()))%" } ?? loadUnknown
    }

    /// As Activity Monitor counts them, 1024 at a time.
    static func loadGigabytes(_ bytes: UInt64?) -> String {
        bytes.map { String(format: "%.1f GB", Double($0) / 1_073_741_824) } ?? loadUnknown
    }

    static func loadSwap(_ bytes: UInt64?) -> String { "Swap \(loadGigabytes(bytes))" }

    static func loadPressure(_ pressure: LoadReading.Pressure?) -> String {
        switch pressure {
        case .enough: "enough"
        case .short: "short"
        case .veryShort: "very short"
        case nil: loadUnknown
        }
    }

    /// A row's second line: "swift-frontend, 14 processes"; one process is its name alone, and nothing when the row has that
    /// name already.
    static func loadDetail(_ row: LoadRow, by reason: LoadState.Reason?) -> String {
        guard row.owner != .others else { return "" }
        let program = reason == .memory ? row.largest : row.heaviest
        let isNamed = row.processes == 1 && row.owner == .program(program)
        let count = row.processes > 1 ? ", \(row.processes) processes" : ""
        return [row.isFromBuild ? "from a build" : nil, isNamed ? nil : program + count].compactMap(\.self).joined(separator: " · ")
    }

    /// The bar as VoiceOver reads it, in one sentence; `most` is "Workdeck › Review screen, 71%".
    static func loadSentence(_ state: LoadState, most: String?) -> String {
        let load = switch state.level {
        case .calm: "This Mac's load"
        case .high: "This Mac is overloaded"
        case .critical: "This Mac is out of memory"
        }
        return "\(load): processor \(loadPercent(state.processor)), memory \(loadPressure(state.pressure)), "
            + "swap \(loadGigabytes(state.swap))" + (most.map { ", mostly \($0)" } ?? "")
    }

    /// The picker's last line: "Leave pane 3 empty".
    static func pickerLeaveEmpty(number: Int) -> String {
        "Leave pane \(number) empty"
    }

    /// The grid's header: "2 of 5 on screen".
    static func onScreen(_ count: Int, of total: Int) -> String {
        "\(count) of \(total) on screen"
    }

    /// After the header's count, in orange, when chats off screen wait for you: "· +1 waiting off screen".
    static func waitingOffScreen(_ count: Int) -> String? {
        count > 0 ? "· +\(count) waiting off screen" : nil
    }

    /// The toolbar button that hides the chat panel (part 2b spec §7), and its help with the keys.
    static func chatPanelButton(hidden: Bool) -> String { hidden ? "Show the chat panel" : "Hide the chat panel" }
    static func chatPanelHelp(hidden: Bool) -> String { chatPanelButton(hidden: hidden) + " (⌥⌘0)" }

    /// The window's shortcuts under the grid (2A), the panes' keys as many as the layout has.
    static func shortcuts(for layout: ControlRoomGridLayout) -> [ControlRoomShortcut] {
        [
            ControlRoomShortcut(keys: "⌥1–\(layout.slotCount)", action: "focus a pane"),
            ControlRoomShortcut(keys: "⌥Z", action: "zoom"),
            ControlRoomShortcut(keys: "⌥N", action: "next that needs you"),
            ControlRoomShortcut(keys: "⌘0", action: "chat list"),
            ControlRoomShortcut(keys: "⌥⌘0", action: "chat panel"),
        ]
    }

    /// "⌥1–4 focus a pane · ⌥Z zoom · ⌥N next that needs you · ⌘0 chat list · ⌥⌘0 chat panel".
    static func shortcutsLine(for layout: ControlRoomGridLayout) -> String {
        shortcuts(for: layout).map(\.text).joined(separator: " · ")
    }

    /// A working pane's state with how long (2A): "working" in its first minute, then "working 22 min", "working 2 h".
    static func paneWorking(since: Date, now: Date) -> String {
        let minutes = Int(max(0, now.timeIntervalSince(since)) / 60)
        if minutes < 1 { return "working" }
        return minutes < 60 ? "working \(minutes) min" : "working \(minutes / 60) h"
    }

    /// Lines of an agent's words shown before "Show more".
    static let collapsedLines = 6
    /// A row's preview is one line; this much of the words is enough to fill it.
    static let previewLength = 200

    /// One step's files, expanded, e.g. "a.swift, b.swift": those its summary does not name already ("Edit a.swift"
    /// names its file; Codex's "apply_patch" names none); `nil` when none is left.
    static func stepFiles(_ step: FeedStep) -> String? {
        let files = step.files.filter { !names(step.summary, file: $0) }
        return files.isEmpty ? nil : files.joined(separator: ", ")
    }

    /// Whether `summary` names `file` as a whole name: "Edit RoadMap.swift" does not name "Map.swift".
    static func names(_ summary: String, file: String) -> Bool {
        guard !file.isEmpty else { return true }
        /// Characters a file name goes on with, so a match next to one is part of a longer name.
        func continuesName(_ character: Character) -> Bool {
            character.isLetter || character.isNumber || "_-.".contains(character)
        }
        var searched = summary.startIndex..<summary.endIndex
        while let found = summary.range(of: file, range: searched) {
            let before = found.lowerBound > summary.startIndex ? summary[summary.index(before: found.lowerBound)] : nil
            let after = found.upperBound < summary.endIndex ? summary[found.upperBound] : nil
            if !(before.map(continuesName) ?? false) && !(after.map(continuesName) ?? false) {
                return true
            }
            searched = summary.index(after: found.lowerBound)..<summary.endIndex
        }
        return false
    }

    /// A day header: "Today", "Yesterday", else the weekday and date in the user's locale.
    static func dayHeader(_ day: Date, today: Date, calendar: Calendar, locale: Locale = .autoupdatingCurrent) -> String {
        let start = calendar.startOfDay(for: day)
        let todayStart = calendar.startOfDay(for: today)
        if start == todayStart {
            return "Today"
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: todayStart), start == yesterday {
            return "Yesterday"
        }
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
            .weekday(.wide)
            .month(.wide)
            .day()
        return day.formatted(style)
    }

    /// The chat's title. Without one its project's name, or, once it ended, what the picker calls it: its row has the project
    /// under it then.
    static func rowTitle(_ chat: ControlRoomChat) -> String {
        if let title = chat.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            return title
        }
        if chat.isNew { return pickerNewChat }
        return chat.status == nil ? pastChatUntitled : chat.chat.project
    }

    /// The time since a row's last activity (spec §12.7): "now" under a minute, "4m", "2h" the same day, "yest." the
    /// day before, then a short date, "Oct 3".
    static func relativeTime(_ date: Date, now: Date, calendar: Calendar, locale: Locale = .autoupdatingCurrent) -> String {
        switch RelativeAge(date, now: now, calendar: calendar) {
        case .now: "now"
        case let .minutes(minutes): "\(minutes)m"
        case let .hours(hours): "\(hours)h"
        case .yesterday: "yest."
        case .earlier: date.formatted(Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone).month(.abbreviated).day())
        }
    }

    /// The same for VoiceOver: "now", "4 minutes ago", "2 hours ago", "yesterday", "October 3".
    static func relativeTimeSpoken(_ date: Date, now: Date, calendar: Calendar, locale: Locale = .autoupdatingCurrent) -> String {
        switch RelativeAge(date, now: now, calendar: calendar) {
        case .now: "now"
        case let .minutes(minutes): minutes == 1 ? "1 minute ago" : "\(minutes) minutes ago"
        case let .hours(hours): hours == 1 ? "1 hour ago" : "\(hours) hours ago"
        case .yesterday: "yesterday"
        case .earlier: date.formatted(Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone).month(.wide).day())
        }
    }

    /// How old a past chat or a branch is, where there is room for it: "now", "40 min", "2 h", "yesterday", "Dec 9".
    static func age(_ date: Date, now: Date, calendar: Calendar = .current, locale: Locale = .autoupdatingCurrent) -> String {
        switch RelativeAge(date, now: now, calendar: calendar) {
        case let .minutes(minutes): "\(minutes) min"
        case let .hours(hours): "\(hours) h"
        case .yesterday: "yesterday"
        case .now, .earlier: relativeTime(date, now: now, calendar: calendar, locale: locale)
        }
    }

    private enum RelativeAge {
        case now, minutes(Int), hours(Int), yesterday, earlier

        init(_ date: Date, now: Date, calendar: Calendar) {
            let seconds = now.timeIntervalSince(date)
            if seconds < 60 {
                self = .now
            } else if seconds < 3600 {
                self = .minutes(Int(seconds / 60))
            } else if calendar.isDate(date, inSameDayAs: now) {
                self = .hours(Int(seconds / 3600))
            } else if let yesterday = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: now)),
                      calendar.isDate(date, inSameDayAs: yesterday) {
                self = .yesterday
            } else {
                self = .earlier
            }
        }
    }

    /// `text` on one line: every run of spaces and line breaks becomes one space.
    static func oneLine(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Everyone's subtitle: "3 chats · 1 waiting"; `nil` when no chat runs (the list says so).
    static func everyoneSummary(live: Int, waiting: Int) -> String? {
        guard live > 0 else { return nil }
        let chats = live == 1 ? "1 chat" : "\(live) chats"
        return waiting > 0 ? "\(chats) · \(waiting) waiting" : chats
    }

    /// A chat's subtitle: "api-server · Claude Code · work · waiting for you"; the account only when it is not the main
    /// one, "ended" once the chat ended.
    static func chatSubtitle(_ chat: FeedChat, state: ControlRoomChatState) -> String {
        [chat.project, chat.agent.name, chat.account, state.word]
            .compactMap(\.self)
            .joined(separator: " · ")
    }

    /// A repository tile's letter: the name's first letter or digit, uppercased; "?" when it has none.
    static func initial(_ project: String) -> String {
        project.first { $0.isLetter || $0.isNumber }.map { String($0).uppercased() } ?? "?"
    }

    /// A time in the feed, "09:05": hours and minutes, so event rows keep one column.
    static func clock(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    /// A steps group's count: "3 steps".
    static func steps(_ count: Int) -> String {
        "\(count) steps"
    }

    /// What VoiceOver reads as a steps group's state: "expanded" or "collapsed".
    static func expansion(_ isExpanded: Bool) -> String {
        isExpanded ? "expanded" : "collapsed"
    }

    /// The capsule over the feed's bottom while messages came below a feed scrolled up (spec §12.8): "↓ 3 new".
    static func newBelow(_ count: Int) -> String {
        "↓ \(count) new"
    }

    /// The same for VoiceOver: "3 new messages below".
    static func newBelowSpoken(_ count: Int) -> String {
        count == 1 ? "1 new message below" : "\(count) new messages below"
    }

    /// A chat's turn whose words were not read: "Finished in 45s", "Finished in 12m", "Finished in 1h 5m".
    static func finished(_ duration: TimeInterval) -> String {
        "Finished in \(shortDuration(duration))"
    }

    static func shortDuration(_ duration: TimeInterval) -> String {
        let seconds = max(0, Int(duration.rounded()))
        guard seconds >= 60 else { return "\(seconds)s" }
        let minutes = seconds / 60
        guard minutes >= 60 else { return "\(minutes)m" }
        let rest = minutes % 60
        return rest == 0 ? "\(minutes / 60)h" : "\(minutes / 60)h \(rest)m"
    }

    static func system(_ line: FeedSystemLine) -> String {
        switch line {
        case let .finished(duration): finished(duration)
        case .interrupted: "Interrupted"
        case .failed: "Failed"
        case .compacting: "Compacting"
        case .ended: "Ended"
        case let .limit(label): label
        case let .reached(limit): limitReached(limit)
        }
    }

    /// The agent's words as plain text, for the list's previews and for words not drawn from their Markdown
    /// (`ControlRoomWords`): fences, heading marks and inline markup (bold, italics, code, links) are dropped, list marks
    /// become bullets, and code inside fences is kept as written.
    static func plain(_ markdown: String) -> String {
        var lines: [String] = []
        var inFence = false
        for line in markdown.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                inFence.toggle()
                continue
            }
            lines.append(inFence ? String(line) : plainLine(String(line)))
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A row's preview: the words as plain text on one line, cut to `previewLength`; headings are left out when
    /// there is more.
    static func previewLine(_ text: String) -> String {
        let lines = text.prefix(previewLength * 4).split(separator: "\n", omittingEmptySubsequences: false)
        let body = lines.filter { $0.prefixMatch(of: headingMark) == nil }
        let shown = body.contains { !$0.allSatisfy(\.isWhitespace) } ? body : lines
        let line = plain(shown.joined(separator: "\n"))
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return String(line.prefix(previewLength))
    }

    /// "## " at a line's start.
    private static var headingMark: Regex<Substring> {
        #/ {0,3}#{1,6}\s+/#
    }

    private static func plainLine(_ line: String) -> String {
        var line = line
        if let heading = line.prefixMatch(of: headingMark) {
            line.removeSubrange(heading.range)
        } else if let item = line.prefixMatch(of: #/(\s*)[-*+]\s+/#) {
            line.replaceSubrange(item.range, with: "\(item.1)• ")
        }
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        guard let parsed = try? AttributedString(markdown: line, options: options) else { return line }
        return String(parsed.characters)
    }
}

/// What a chat's row says (spec §12.7): its title, bold while it waits and gray while idle; under it what it asks, in
/// orange, while it waits, else its plan limit in orange when it is at one (dialogs spec §5), else the last words'
/// preview in gray (what it is doing when none was read); under an ended chat's, its project (0M), as Ended has no
/// repositories; and its help tag, the title with the agent and the account, which the row leaves out. A chat of another Mac
/// has no words here: the line says what it does (other Macs spec §6), and the help tag which Mac it is on or why it cannot be
/// opened. One without a message yet, wherever it runs, is a gray "new chat" and says so; one that was resumed has its title
/// and is idle. Display-only: the description and the mirror leave the text out.
nonisolated struct ControlRoomRowText: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    let title: String
    let line: String
    /// The title in bold.
    let isWaiting: Bool
    /// The line in orange.
    let isOrange: Bool
    /// The plan limit it is at, also while the line says what it asks; the rail, which has no line, reads it.
    let limit: String?
    /// An ended chat's project, which no repository's header names; the rail, which has no line, reads it.
    let project: String?
    /// The title in gray: the chat is idle, as artboard 0 draws a chat that neither works nor waits. Any other live
    /// chat's title is in the primary color, and an ended chat's too, dimmed with its row.
    let isQuiet: Bool
    let help: String
    /// The computer's own name of the other Mac it is on, for the help tag and VoiceOver.
    let macFullName: String?

    /// `waitingLine`: what the chat asks (`ControlRoomController.waitingLine`); `limitLine`: the limit it is at
    /// (`ControlRoomText.limitLine`); `preview`: its last words on one line; `hasTmux`: this Mac has tmux.
    init(_ chat: ControlRoomChat, waitingLine: String?, limitLine: String? = nil, preview: String?, hasTmux: Bool = true) {
        let limitLine = chat.isBlank ? nil : limitLine
        title = ControlRoomText.rowTitle(chat)
        isWaiting = chat.status == .waiting
        isQuiet = chat.status == .idle
        isOrange = isWaiting || limitLine != nil
        limit = limitLine
        project = chat.status == nil ? chat.chat.project : nil
        macFullName = chat.macFullName ?? chat.macName
        if chat.status == nil {
            line = chat.chat.project
        } else if chat.isNew {
            line = ControlRoomText.noMessageYet
        } else if chat.macName != nil {
            line = isWaiting ? ControlRoomTag.needsYou.text : chat.status == .working ? chat.step ?? chat.state.word : chat.state.word
        } else if isWaiting {
            line = waitingLine ?? SessionsText.statusText(.waiting)
        } else if let limitLine {
            line = limitLine
        } else if let preview, !preview.isEmpty {
            line = preview
        } else {
            line = chat.state.word
        }
        if let macFullName, !chat.inTmux {
            help = ControlRoomText.notInTmux(on: macFullName)
        } else if macFullName != nil, !hasTmux {
            help = ControlRoomText.needsTmuxHere
        } else {
            help = [title, macFullName, chat.chat.agent.name, chat.chat.account].compactMap(\.self).joined(separator: " · ")
        }
    }

    var description: String {
        "ControlRoomRowText"
    }

    var customMirror: Mirror {
        Mirror(self, children: [])
    }
}

/// One part of a "needs you" message's bubble, in order (spec §12.4): the hook's summary, a command, or a question
/// whose options sit under it as capsules. It holds the waiting call's text for display only: its description and
/// mirror leave the text out.
nonisolated enum NeedsYouLine: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    /// The hook's one-line summary, e.g. "Bash · Run npm run migrate".
    case request(String)
    /// A question as its own short paragraph, its header left out, with its options.
    case question(NeedsYouQuestion)
    /// A shell command, as written.
    case command(String)

    /// What the message shows for its request and the call it waits on: an `AskUserQuestion`'s questions without the
    /// request line (the tool's name), a command under the request line, else the request line alone. `answered`: the
    /// chat moved on.
    static func lines(request: String, call: PendingCall?, answered: Bool = false) -> [NeedsYouLine] {
        let requestLine = request.isEmpty ? [] : [NeedsYouLine.request(request)]
        switch call {
        case let .questions(questions) where !questions.isEmpty:
            return questions.map { .question(NeedsYouQuestion($0, answered: answered)) }
        case let .command(command) where !command.allSatisfy(\.isWhitespace):
            return requestLine + [.command(command)]
        case .questions, .command, .file, nil:
            return requestLine
        }
    }

    var description: String {
        "NeedsYouLine"
    }

    var customMirror: Mirror {
        Mirror(self, children: [])
    }
}

/// A question of a "needs you" message: its text in the bubble, its options as capsules under it (each with its
/// description as a hint on hover), and "Choose any" while it waits when it takes several. Answered, the options the
/// user chose stand out, with what they typed and their note. Display only, as `NeedsYouLine`.
nonisolated struct NeedsYouQuestion: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    let text: String
    let options: [NeedsYouOption]
    /// "Choose any" when the question takes several of its options and waits, else `nil`.
    let caption: String?
    /// What the user typed instead of or besides the options.
    let typed: String?
    /// A note the user added to their answer.
    let note: String?

    init(_ question: AskedQuestion, answered: Bool = false) {
        text = question.question
        let chosen = Set(question.answer?.chosen ?? [])
        options = question.options.enumerated().map {
            NeedsYouOption(number: $0.offset + 1, label: $0.element.label, detail: $0.element.detail, isChosen: chosen.contains($0.offset))
        }
        caption = question.allowsSeveral && !answered && question.answer == nil ? ControlRoomText.chooseAny : nil
        typed = question.answer?.typed
        note = question.answer?.note
    }

    var description: String {
        "NeedsYouQuestion(\(options.count) options)"
    }

    var customMirror: Mirror {
        Mirror(self, children: [])
    }
}

/// An option as a capsule under its question, numbered from 1 as the terminal numbers them; its description is a hint
/// on hover and part of what VoiceOver reads for it. Display only, as `NeedsYouLine`.
nonisolated struct NeedsYouOption: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    let number: Int
    let label: String
    /// The option's description, shown as the capsule's hint and read with its label.
    let detail: String?
    /// The user chose it.
    var isChosen = false
    /// Its number shows: a permission's choices outside Workdeck's tmux have none (its menu cannot be read there).
    var isNumbered = true

    /// "1 · Postgres"; "Yes" unnumbered.
    var capsule: String {
        isNumbered ? "\(number) · \(label)" : label
    }

    /// What VoiceOver reads, the description included: "Option 1, Postgres, The production database, chosen". A label,
    /// not a hint, so it stays when the message reads as one element.
    var spoken: String {
        [isNumbered ? "Option \(number)" : "Option", label, shownDetail, isChosen ? "chosen" : nil].compactMap(\.self).joined(separator: ", ")
    }

    /// The description as shown, `nil` when there is none.
    var shownDetail: String? {
        guard let detail, !detail.allSatisfy(\.isWhitespace) else { return nil }
        return detail
    }

    var description: String {
        "NeedsYouOption(\(number))"
    }

    var customMirror: Mirror {
        Mirror(self, children: [])
    }
}

/// One of the window's shortcuts under the grid: its keys, drawn monospaced, and what they do.
nonisolated struct ControlRoomShortcut: Equatable, Sendable {
    let keys: String
    let action: String

    /// "⌥Z zoom".
    var text: String {
        "\(keys) \(action)"
    }
}

/// Other Macs in the list, and the cards that add and remove one (other Macs spec §5, §6).
nonisolated extension ControlRoomText {
    /// This Mac's heading in the list, and what a click on a Mac's offers.
    static let thisMac = "This Mac"
    static let macTryNow = "Try Now"
    static let macSettings = "Settings"
    /// What VoiceOver says of a Mac's heading, and of the dots at its end.
    static let macFolded = "folded"
    static let macUnfolded = "unfolded"
    static func macOptions(_ mac: String) -> String { "Options for \(mac)" }
    static let macRename = "Rename"
    static let macRemove = "Remove"

    /// Under a Mac's heading (other Macs clarity spec §3), and what How to says to do on that Mac.
    static let macHooksOff = "Session hooks are off there, so its chats do not show."
    static let macNoTmux = "No tmux there: its terminals do not open here."
    static let macHowTo = "How to"
    static let macHelpDone = "Done"
    static func macConnectClaude(on mac: String) -> String {
        "On \(mac): open Workdeck → Settings → Claude Code → Session hooks → Connect"
    }
    static func macConnectCodex(on mac: String) -> String {
        "On \(mac): open Workdeck → Settings → Codex → Session hooks → Connect"
    }
    static func macInstallTmux(on mac: String) -> AttributedString {
        var command = AttributedString(setupInstallCommand)
        command.inlinePresentationIntent = .code
        // The command first: a Mac with 1.5.1 has no Set up Control Room.
        return AttributedString("On \(mac): run ") + command + AttributedString(" in Terminal, or choose Install tmux in Workdeck's Set up Control Room.")
    }

    static let addMac = "Add a Mac"
    /// The list's last row.
    static let addMacLink = "Add a Mac"
    static let addMacNote = "See its chats here and work in them."
    /// What the other Mac needs, first of all.
    static let addMacThereFirst = "On the other Mac:"
    static let addMacSteps = ["1. Open Workdeck.", "2. Turn on **Remote Login**: System Settings → General → Sharing."]
    static let addMacNetwork = "On this network"
    static let addMacConfig = "From your SSH config"
    static let addMacLine = "Not in the list"
    static let addMacPlaceholder = "Paste an invitation, or type user@host"
    static let addMacInvitationHint = "An invitation is made on that Mac, in Workdeck's Settings → Macs."
    static let addMacInvitationCut = "This invitation is not complete. Copy it again."
    static let addMacUser = "User name on that Mac"
    static let addMacUserPlaceholder = "sam"
    static let addMacPassword = "Password on that Mac"
    static let addMacPasswordNote = "Used once, not saved. First time on this Mac: sign in only on a network you trust."
    static let addMacFootnote = "Workdeck adds a key of its own there. It can only run Workdeck."
    static let addMacConfirm = "Add Mac"
    /// In its place where it takes a name and a password.
    static let addMacSignIn = "Sign In"
    /// The main button for VoiceOver while the Mac is added.
    static let addMacAdding = "Adding the Mac"
    static let addMacTryAgain = "Try Again"
    static let addMacCopyCommand = "Copy Command"
    static let addMacOpenSettings = "Open Settings"
    /// Installs Workdeck; the README's line.
    static let installCommand = "curl -fsSL https://luckywins.github.io/Workdeck/install.sh | bash"

    /// The box over the card's buttons: its bold line, then the one under it or under its fields; `nil` while there is none.
    static func addMacBox(_ way: AddMacModel.Way, name: String) -> (title: String, note: String)? {
        switch way {
        case .nothing: nil
        case .looking: (name, MacsText.state(.connecting, now: .distantPast))
        case let .password(mac): ("Sign in to \(mac)", addMacPasswordNote)
        case let .key(mac, through):
            ("Your SSH key opens \(mac)", (through.map { "Through \($0), as in your SSH config. " } ?? "") + "No password needed.")
        case let .invitation(mac, minutes):
            ("Invitation from \(mac)", "No password needed. Good for \(minutes) more \(minutes == 1 ? "minute" : "minutes"), once.")
        }
    }

    /// The added Mac in the steps for it: its short name is still being typed.
    private static let addMacThat = "that Mac"
    /// What the added Mac has and lacks for its chats to show and open here, in the words of its heading's line and How to.
    static func addMacThere(_ state: MacState) -> [(title: String, note: [AttributedString], isDone: Bool)] {
        // As its chats show with either agent's.
        let (hasTmux, hasHooks) = (state.hasTmux, state.hasClaudeHooks || state.hasCodexHooks)
        guard !hasTmux || !hasHooks else { return [("Its chats are in the list.", [], true)] }
        return [
            hasTmux ? ("tmux", ["Installed there"], true)
                : (macNoTmux, ControlRoomMacNote.noTmux.steps(on: addMacThat), false),
            hasHooks ? ("Session hooks", ["On there"], true)
                : (macHooksOff, ControlRoomMacNote.hooksOff.steps(on: addMacThat), false),
        ]
    }
    static func addMacAdded(_ mac: String) -> String { "\(mac) is added" }
    static let addMacBeside = "Shown beside its chats:"

    static func renameMacTitle(_ mac: String) -> String { "Rename “\(mac)”" }
    static let renameMacField = "Short name"
    static let renameMacNote = "Up to 12 characters. Empty gives the suggested name back."
    static let renameMac = "Rename"
    static let macIcon = "Icon"

    static func removeMacTitle(_ mac: String) -> String { "Remove \(mac)?" }
    static let removeMac = "Remove"
    /// The main button for VoiceOver while the Mac there is asked.
    static let removeMacRemoving = "Removing the Mac"

    /// `keyStays`: the Mac there cannot be asked to take this one's key out, or did not say that it did. `isGone`: it took
    /// the key out before.
    static func removeMacMessage(keyStays: Bool, isGone: Bool) -> String {
        "Its chats leave this Mac\(keyStays || isGone ? "." : ", and this Mac's key is taken out there.") Chats there keep running."
    }

    static func removeMacKeyStays(_ mac: String) -> String {
        "\(mac) is offline, so this Mac's key stays there. Take it out there too, in Workdeck's Settings → Macs."
    }
}
