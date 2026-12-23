import Foundation

/// A screen of the interactive view (spec §5). The view keeps a stack of them; Esc goes back one.
nonisolated enum Screen: Equatable, Sendable {
    case home
    case chats
    case limits
    case help
    /// `/lid`: Closed-Lid Mode, asked of the running app (spec §5.8).
    case lid
    /// The warning before turning Closed-Lid Mode off.
    case confirmLidOff
    /// `/new`: the projects a new chat can start in.
    case newChat
    case accountPicker(AccountPicker)
    /// The warning before continuing a chat that is open elsewhere.
    case confirm(Confirmation)
    /// The question before a chat in Workdeck's tmux is ended (end chat spec).
    case confirmEnd(ChatEndQuestion)
    /// A note of a few lines, `\n` between them, e.g. where a live session runs.
    case note(String)
    /// A chat's actions, the Chats window's `…` menu.
    case actions(ChatSummary)
    /// A project's actions by its directory name (`ChatGroup.id`): only `Default account…` (settings spec §5.5).
    case projectActions(String)
    /// `Install tmux with Homebrew?` (spec §5.5).
    case installTmux
    /// Continuing or starting a chat without tmux: run it in this terminal, install tmux first, or cancel.
    case runHere(RunHereQuestion)
    /// `/settings`: Workdeck's settings and accounts, asked of the running app (settings spec §5.1).
    case settings
    /// The battery floor's values in a question box, the current one marked (settings spec §5.2).
    case batteryFloor
    /// The window's text beside Fetch usage, asked before it turns on (settings spec §5.2).
    case fetchUsageWarning
    /// The diff of Connect or Disconnect, scrolled with ↑↓ (settings spec §5.3).
    case review(LinkReview)
    /// The question after the diff: `Connect the status line?`.
    case confirmReview(LinkReview)
    /// An extra account's actions by its name, as the window's buttons on its row (settings spec §5.4).
    case accountActions(String)
    /// The name of a new account, typed into `InteractiveState.filter`, checked as the window checks it.
    case addAccount
    /// The window's question before removing the account with this name.
    case confirmRemove(String)
    /// `Update Workdeck A → B?` after `/update` found a newer version (settings spec §5.6).
    case confirmUpdate(from: String, to: String)
    /// `/macs`: the Macs that see this one and those seen from here (other Macs spec §5).
    case macs
    /// Its Add a Mac, with the sign-in box while `MacsEntry.signIn` has one.
    case addMac
    case macActions(MacsReport.Row)
    case confirmRemoveMac(MacsReport.Row)
}

/// A row of `/settings`, in the order drawn (settings spec §5.1). `helper` and `version` only show: ↑↓ skip them.
nonisolated enum SettingsRow: Hashable, Sendable {
    case launchAtLogin
    case batteryFloor
    case helper
    case statusLine
    case claudeHooks
    case fetchUsage
    case tmuxChats
    /// An account by its instance name.
    case account(String)
    case addAccount
    case codexHooks
    case version

    var isSelectable: Bool {
        self != .helper && self != .version
    }

    /// The row a `set` request changes.
    init(_ setting: LinkSetting) {
        switch setting {
        case .launchAtLogin: self = .launchAtLogin
        case .batteryFloor: self = .batteryFloor
        case .fetchUsage: self = .fetchUsage
        case .tmuxChats: self = .tmuxChats
        }
    }

    /// Its identity among the screen's items (`InteractiveModel.itemKeys`).
    var key: String {
        switch self {
        case .launchAtLogin: "settings:launch-at-login"
        case .batteryFloor: "settings:battery-floor"
        case .helper: "settings:helper"
        case .statusLine: "settings:status-line"
        case .claudeHooks: "settings:claude-hooks"
        case .fetchUsage: "settings:fetch-usage"
        case .tmuxChats: "settings:tmux-chats"
        case .account(let name): "settings:account:" + name
        case .addAccount: "settings:add-account"
        case .codexHooks: "settings:codex-hooks"
        case .version: "settings:version"
        }
    }
}

/// A line the app answered about a row, such as a refusal, drawn under that row until the next change.
nonisolated struct SettingsNote: Equatable, Sendable {
    var row: SettingsRow
    var text: String
    /// A line of its own under the text, such as the alias line to delete from `~/.zshrc`.
    var detail: String? = nil
}

/// The question asked before a chat runs in this terminal because tmux is missing (spec §5.5).
nonisolated struct RunHereQuestion: Equatable, Sendable {
    /// The question's first line, e.g. `Run "Fix due date colors" in this terminal?`.
    var title: String
    /// The effect `1. Run here` runs, with `here: true`.
    var then: InteractiveEffect
}

/// The question box that picks an account (spec §5.4).
nonisolated struct AccountPicker: Equatable, Sendable {
    nonisolated enum Purpose: Equatable, Sendable {
        case continueChat(ChatSummary)
        /// The folder a new chat starts in, and the project's label for the question.
        case newChat(URL, String)
        case link(ChatSummary)
        case unlink(ChatSummary)
        /// The project's Default Account, by its directory name; the first choice, `None`, clears it.
        case defaultAccount(String)
    }

    var purpose: Purpose
    /// Instance names, in the order the box numbers them.
    var choices: [String]
}

/// Continuing `chat` with `target` while a live session has it open in `host` (`ClaudeSession.hostName`).
nonisolated struct Confirmation: Equatable, Sendable {
    var chat: ChatSummary
    var target: String
    var host: String
    /// The session of Workdeck's tmux the live one runs in (`InteractiveData.tmuxName(for:)`), where the box offers
    /// attaching first; `nil` outside it.
    var tmuxName: String?

    var inTmux: Bool { tmuxName != nil }
}

/// Where a screen under the top one was left, so going back returns there.
nonisolated struct SavedPosition: Equatable, Sendable {
    var selection: Int
    var filter: String
    /// The selected item's identity (`InteractiveModel.itemKeys`), found again even if the data changed meanwhile.
    var key: String?
}

/// Everything the view draws from; the model changes it, the screens turn it into lines.
nonisolated struct InteractiveState: Equatable, Sendable {
    var data: InteractiveData
    /// Home at the bottom, the screen shown at the top.
    var stack: [Screen] = [.home]
    /// What was typed to filter the top screen's list.
    var filter = ""
    /// The selected row among the top screen's items (`InteractiveModel.itemKeys`).
    var selection = 0
    /// The text typed after `/`; `nil` while the command menu is closed.
    var commandMenu: String?
    /// The highlighted row of the command menu among `CommandMenu.matches`.
    var commandSelection = 0
    /// The terminal's rows, set by the loop at start and on resize; scrolling screens stop at their last row with it.
    var viewHeight = 24
    /// The terminal's columns, kept like `viewHeight`: the review's notes wrap to it, so its scroll limit follows it.
    var viewWidth = 80
    /// The Chats screen's account filter; `nil` for all accounts.
    var chatsAccount: String?
    /// The Chats screen shows every chat instead of the last 30 days.
    var chatsAll = false
    /// A line under the hints, cleared by the next key.
    var message: StyledLine?
    /// Advanced by the loop's tick; picks a working session's spinner frame.
    var spinnerFrame = 0
    /// Set when ⏎ asks to run `claude`, until the loop has run it, so a second ⏎ launches nothing.
    var isLaunching = false
    /// One per screen under the top one.
    var saved: [SavedPosition] = []
    /// The time of the last key, so item lists that depend on it (the Chats period) are the same wherever asked.
    var now = Date()
    /// What the app answered about a row of `/settings` (a refusal), under that row; cleared by the next change.
    var settingsNote: SettingsNote?
    /// What is typed on `/macs`.
    var macs = MacsEntry()
    /// Set while `/settings` or `/macs` waits for the app to start (`AppLinkClient.ensureApp`): the screen says so instead of
    /// asking, until the answer.
    var isStartingApp = false

    var screen: Screen {
        stack.last ?? .home
    }
}

/// What the view asks the loop to do; accounts are instance names, resolved where the effect runs. `here` runs
/// `claude` in this terminal; otherwise the chat runs in Workdeck's tmux and the view attaches to it (spec §5.5).
nonisolated enum InteractiveEffect: Equatable, Sendable {
    case quit
    case continueChat(ChatSummary, String, here: Bool)
    /// A new chat in the folder with the account.
    case newChat(URL, String, here: Bool)
    /// Attach to the session of Workdeck's tmux with this name (which is not always the chat's ID).
    case attach(String)
    case link(ChatSummary, String)
    case unlink(ChatSummary, String)
    /// Ends the chat's session of Workdeck's tmux, if what the question said still holds.
    case endChat(ChatEndQuestion)
    /// `brew install tmux` in this terminal, then the data is read again.
    case installTmux
    /// Reads Closed-Lid Mode from the app again.
    case loadLid
    /// Turns Closed-Lid Mode on or off through the app, then reads it.
    case setLid(Bool)
    /// Reads the settings and accounts from the app, starting it when it is not running.
    case loadSettings
    /// Changes a setting through the app, which answers with the settings; a refusal is a note under its row.
    case setSetting(LinkSetting, LinkValue)
    /// Asks the app for the diff of connecting or disconnecting; it answers with the diff, new settings or an error.
    case review(LinkReviewKind, SettingsReviewAction)
    /// Sends the app the digest of the diff shown, which writes it unless the files changed since.
    case applyReview(LinkReview)
    /// Adds the account through the app, which opens no Terminal, then signs in to it unless its folder is signed in.
    case addAccount(String)
    /// Runs `claude` for the account to log in: in Workdeck's tmux, here at the Mac without tmux, never over SSH
    /// without tmux (settings spec §5.4); then `/settings` asks the app again.
    case signIn(String)
    /// Removes the account through the app, as the window's Remove.
    case removeAccount(String)
    /// Turns the account on (`true`) or off through the app, as the window's switch; it answers with the settings.
    case setAccountPower(String, Bool)
    /// Sets or clears (`nil`) a project's Default Account through the app, which checks both; the data is read again so
    /// the header follows.
    case setDefaultAccount(project: String, account: String?)
    /// Checks the feed with the app's `install.sh`; a newer version is asked about, otherwise the message line says why.
    case checkUpdate
    /// Leaves the view, so `CLIRunner` installs the update in the terminal it gives back (settings spec §5.6).
    case installUpdate
    /// Reads other Macs from the app, starting it when it is not running.
    case loadMacs
    case inviteMac
    case cancelMacInvitation
    /// Has the app sign in to a Mac and add it.
    case addMac(MacToAdd)
    /// By the row's ID, as the next.
    case tryMac(String)
    case removeMac(String, wasConnected: Bool)
}
