import Foundation
import Observation

/// How many chats Control Room lists, and of how many repositories.
nonisolated struct FoundChats: Equatable, Sendable {
    var chats: Int
    var repositories: Int
}

/// Something Control Room needs on this Mac.
nonisolated enum SetupItem: Hashable, Sendable {
    case hooks(account: String), codexHooks, tmux, remoteLogin, launchAtLogin

    /// As it is kept once hidden: without the account's name.
    var name: String {
        switch self {
        case .hooks: "hooks"
        case .codexHooks: "codexHooks"
        case .tmux: "tmux"
        case .remoteLogin: "remoteLogin"
        case .launchAtLogin: "launchAtLogin"
        }
    }

    /// For seeing this Mac from others, not for its own chats.
    var isForOtherMacs: Bool { self == .remoteLogin || self == .launchAtLogin }
}

/// Where an item is, and so what its button does. `unknown`: not read yet, or it could not be found out.
nonisolated enum SetupStep: Equatable, Sendable {
    case done, connect, installTmux, needsBrew, installing, turnOn, openSharing(notAllowed: Bool), unknown

    var isMissing: Bool { self != .done && self != .unknown }
}

nonisolated struct SetupRow: Equatable, Sendable {
    let item: SetupItem
    let step: SetupStep
}

/// What the setup check reads and changes: the app's own, or a test's.
@MainActor
struct SetupSources {
    let controlRoom: ControlRoomController
    let settings: ClaudeCodeSettings
    let sessions: ClaudeSessionsController
    let codex: CodexSessionsController
    let tmux: any WorkdeckTmuxing
    let app: AppSettings
    let visitors: VisitorsController
    /// The names of the accounts that are on.
    let accounts: () -> [String]
    let userName: String
    let facts: any SetupFactsReading
    let launcher: any TerminalLaunching
    /// A page in the browser, or of System Settings.
    let openURL: (URL) -> Void
    let showTerminal: () -> Void
    var now: () -> Date = { Date() }
}

/// What Control Room needs on this Mac, as it is now (other Macs clarity spec §6): for the setup card, which first run shows
/// with its introduction, and the line under the list. One for the app's life, so that an installation in Terminal is
/// remembered while the card is closed. It looks only when it is told to (`ControlRoomSetupWatch`).
@MainActor @Observable
final class SetupModel {
    /// Terminal is taken to have given up on tmux after this long.
    nonisolated static let installLimit: TimeInterval = 15 * 60
    nonisolated static let brewPage = URL(string: "https://brew.sh")!

    @ObservationIgnored private let sources: SetupSources
    @ObservationIgnored private let store: ControlRoomGridStore
    /// The card shows its introduction: it opened for someone who had not seen it.
    private(set) var isFirstRun = false

    /// The accounts whose settings have no session hooks; `nil` until they were read.
    private var accountsWithoutHooks: Set<String>?
    private var hasCodex = false
    private var hasCodexHooks: Bool?
    private var isTmuxInstalled: Bool
    private var hasBrew = false
    private var installingSince: Date?
    private var remoteLogin: RemoteLoginAccess?
    /// Why Launch at login did not turn on, in macOS's words.
    private(set) var launchProblem: String?
    private(set) var terminalFailed = false
    /// The names of what was missing when the line was hidden and has been since.
    private var hidden: Set<String>
    /// Counts the looks: one that a newer look overtook says nothing.
    @ObservationIgnored private var looks = 0

    init(sources: SetupSources, store: ControlRoomGridStore) {
        self.sources = sources
        self.store = store
        hidden = store.loadSetupHidden()
        isTmuxInstalled = sources.tmux.isAvailable
        hasBrew = sources.facts.brew() != nil
    }

    // MARK: What there is

    var rows: [SetupRow] {
        let items = sources.accounts().map { SetupItem.hooks(account: $0) } + (hasCodex ? [.codexHooks] : [])
            + [.tmux, .remoteLogin, .launchAtLogin]
        return items.map { SetupRow(item: $0, step: step(of: $0)) }
    }

    /// How many rows are missing.
    var left: Int { rows.count { $0.step.isMissing } }

    /// What the line under the list names; the second half counts only with a visitor let in. Nothing while all that is
    /// missing was hidden, and before the first look.
    var firstMissing: SetupItem? { accountsWithoutHooks == nil ? nil : missing.first { !hidden.contains($0.name) } }

    private var missing: [SetupItem] {
        rows.filter { $0.step.isMissing && (!$0.item.isForOtherMacs || hasVisitors) }.map(\.item)
    }

    private var hasVisitors: Bool { !sources.visitors.visitors.isEmpty }

    func step(of item: SetupItem) -> SetupStep {
        switch item {
        case let .hooks(account):
            guard let accountsWithoutHooks else { return .unknown }
            // Without main's the other accounts' chats are not listed either.
            return sources.sessions.isHooksConnected && !accountsWithoutHooks.contains(account) ? .done : .connect
        case .codexHooks:
            guard let hasCodexHooks else { return .unknown }
            return sources.codex.isHooksConnected && hasCodexHooks ? .done : .connect
        case .tmux:
            if isTmuxInstalled { return sources.settings.runsTerminalChatsInTmux ? .done : .turnOn }
            return isInstalling ? .installing : hasBrew ? .installTmux : .needsBrew
        case .remoteLogin:
            return switch remoteLogin {
            case .off: .openSharing(notAllowed: false)
            case .notAllowed: .openSharing(notAllowed: true)
            case .allowed: .done
            case .unknown, nil: .unknown
            }
        case .launchAtLogin:
            return sources.app.launchAtLogin ? .done : .turnOn
        }
    }

    /// Terminal installs tmux, as far as is known.
    var isInstalling: Bool { installingSince != nil }

    var userName: String { sources.userName }

    /// Remote Login answers, though who may sign in could not be found out.
    var isRemoteLoginOn: Bool { sources.visitors.isRemoteLoginOn == true }

    /// The list's live and ended chats, a worktree's under its repository; `nil` while the kept days are still read.
    var found: FoundChats? {
        let room = sources.controlRoom
        guard !room.isLoading else { return nil }
        let chats = room.live + room.ended
        return FoundChats(chats: chats.count, repositories: Set(chats.map(\.chat.project)).count)
    }

    // MARK: Looking

    /// The hooks as Workdeck's own Connect and Disconnect left them, the accounts, and whether a Mac sees this one: a change
    /// of these asks for a look.
    var kept: [String] {
        let sessions = sources.sessions
        return sources.accounts() + ["\(sessions.hooksStatus)", "\(sources.codex.hooksStatus)", "\(hasVisitors)"]
            + sessions.instanceHooks.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value.status)" }
    }

    func refresh() async {
        await refresh(all: true)
    }

    /// `all` false, for the line alone: Remote Login, which takes programs to look at, only while it counts there.
    func refresh(all: Bool) async {
        looks += 1
        let look = looks
        lookForTmux()
        hasCodex = sources.facts.hasCodex()
        sources.app.refreshLaunchAtLogin()
        if sources.app.launchAtLogin { launchProblem = nil }
        let without = await sources.sessions.accountsWithoutHooks()
        let codexHooks = await sources.codex.readsHooksConnected()
        guard look == looks else { return }
        (accountsWithoutHooks, hasCodexHooks) = (without, codexHooks)
        forgetFixed()
        guard all || hasVisitors else { return }
        await sources.visitors.refresh()
        let access = await sources.facts.remoteLogin(isOn: sources.visitors.isRemoteLoginOn)
        guard look == looks else { return }
        remoteLogin = access
        forgetFixed()
    }

    /// Whether tmux is there by now; what is looked at again and again while Terminal installs it.
    func lookForTmux() {
        isTmuxInstalled = sources.tmux.isAvailable
        hasBrew = sources.facts.brew() != nil
        if isTmuxInstalled || installingSince.map({ sources.now().timeIntervalSince($0) >= Self.installLimit }) == true { installingSince = nil }
        if isTmuxInstalled { terminalFailed = false }
        forgetFixed()
    }

    // MARK: Doing

    /// What the row's button does. For hooks their review is made; whoever asks opens Settings, which shows it.
    func act(on item: SetupItem) {
        switch (item, step(of: item)) {
        case (.hooks, .connect): sources.sessions.reviewHooksInSettings()
        case (.codexHooks, .connect): sources.codex.reviewHooksInSettings()
        case (.tmux, .installTmux): install()
        case (.tmux, .needsBrew): sources.openURL(Self.brewPage)
        case (.tmux, .installing): sources.showTerminal()
        case (.tmux, .turnOn):
            // It may have been removed since.
            lookForTmux()
            if isTmuxInstalled { sources.settings.runsTerminalChatsInTmux = true }
        case (.remoteLogin, .openSharing): sources.openURL(MacsSettingsSection.sharing)
        case (.launchAtLogin, .turnOn): launchProblem = sources.app.setLaunchAtLogin(true)
        default: break
        }
        forgetFixed()
    }

    /// In Terminal, so that one sees what runs.
    private func install() {
        guard let brew = sources.facts.brew() else { return lookForTmux() }
        let since = sources.now()
        (installingSince, terminalFailed) = (since, false)
        Task { [launcher = sources.launcher] in
            guard await !launcher.open("\(ShellCommand.quoted(brew)) install tmux"), installingSince == since else { return }
            (installingSince, terminalFailed) = (nil, true)
        }
    }

    // MARK: The line, and first run

    /// The line's ×: until something else goes missing, or one of these does again once it was there.
    func hideLine() {
        setHidden(hidden.union(missing.map(\.name)))
    }

    private func forgetFixed() {
        guard !hidden.isEmpty else { return }
        let rows = rows
        // One of several accounts keeps its name hidden.
        let fixed = Set(rows.filter { $0.step == .done }.map(\.item.name)).subtracting(rows.filter { $0.step != .done }.map(\.item.name))
        setHidden(hidden.subtracting(fixed))
    }

    private func setHidden(_ names: Set<String>) {
        guard names != hidden else { return }
        hidden = names
        store.saveSetupHidden(names)
    }

    /// The card is about to open.
    func willShow() {
        isFirstRun = !store.loadWelcomeShown()
    }

    /// The card is on screen, or was answered.
    func seen() {
        store.saveWelcomeShown()
    }
}
