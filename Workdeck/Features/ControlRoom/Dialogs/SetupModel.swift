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

    /// What can be missing of it, as it is kept once hidden. Without the account's name: main's hooks, which hide every chat,
    /// are apart from another account's, which hide only its own.
    var kinds: [String] {
        switch self {
        case .hooks(ClaudeInstance.mainName): ["hooks"]
        case .hooks: ["hooks.extra"]
        case .codexHooks: ["codexHooks"]
        case .tmux: ["tmux", "tmux.off"]
        case .remoteLogin: ["remoteLogin"]
        case .launchAtLogin: ["launchAtLogin"]
        }
    }

    /// For seeing this Mac from others, not for its own chats.
    var isForOtherMacs: Bool { self == .remoteLogin || self == .launchAtLogin }
}

/// Where an item is, and so what its button does. `stillInstalling`: for so long that it can be tried again. `unknown`: not
/// read yet, or it could not be found out.
nonisolated enum SetupStep: Equatable, Sendable {
    case done, connect, installTmux, needsBrew, installing, stillInstalling, turnOn, openSharing(notAllowed: Bool), unknown

    var isMissing: Bool { self != .done && self != .unknown }
}

nonisolated struct SetupRow: Equatable, Sendable {
    let item: SetupItem
    let step: SetupStep

    /// What is missing, as it is kept once hidden; `nil` while nothing is, or it is not known.
    var missingKind: String? {
        guard step.isMissing else { return nil }
        return item == .tmux && step == .turnOn ? "tmux.off" : item.kinds.first
    }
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
    /// "Show" becomes "Try Again" after this long.
    nonisolated static let retryAfter: TimeInterval = 60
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
    /// It takes longer than an installation does.
    private var canRetry = false
    /// Why no review came of a row's Connect….
    private var connectProblems: [SetupItem: String] = [:]
    private var remoteLogin: RemoteLoginAccess?
    /// Why Launch at login did not turn on, in macOS's words.
    private(set) var launchProblem: String?
    private(set) var terminalFailed = false
    /// The kinds of what was missing when the line was hidden and has been since.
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

    /// Every row is done.
    var isAllSet: Bool { rows.allSatisfy { $0.step == .done } }

    /// What the line under the list names; the second half counts only with a visitor let in. Nothing while all that is
    /// missing was hidden, and before the first look.
    var firstMissing: SetupItem? {
        accountsWithoutHooks == nil ? nil : missing.first { $0.missingKind.map(hidden.contains) == false }?.item
    }

    private var missing: [SetupRow] {
        rows.filter { $0.step.isMissing && (!$0.item.isForOtherMacs || hasVisitors) }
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
            return isInstalling ? canRetry ? .stillInstalling : .installing : hasBrew ? .installTmux : .needsBrew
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

    /// `all` false, for the line alone: Remote Login, which takes programs to look at, and the login item, which macOS is asked
    /// for on the main actor, only while they count there. The card gets no kept answer: one comes back to it from System
    /// Settings.
    func refresh(all: Bool) async {
        looks += 1
        let look = looks
        lookForTmux()
        hasCodex = sources.facts.hasCodex()
        planAgain()
        if all || hasVisitors { sources.app.refreshLaunchAtLogin() }
        if sources.app.launchAtLogin { launchProblem = nil }
        let without = await sources.sessions.accountsWithoutHooks()
        let codexHooks = await sources.codex.readsHooksConnected()
        guard look == looks else { return }
        (accountsWithoutHooks, hasCodexHooks) = (without, codexHooks)
        forgetFixed()
        guard all || hasVisitors else { return }
        await sources.visitors.refresh(isFresh: all)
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
        canRetry = installingSince.map { sources.now().timeIntervalSince($0) >= Self.retryAfter } ?? false
        if isTmuxInstalled { terminalFailed = false }
        forgetFixed()
    }

    // MARK: Doing

    /// Why no review came of the row's Connect…, as long as that is so.
    func connectProblem(of item: SetupItem) -> String? { connectProblems[item] }

    /// What the row's button does. `true` when a review of hooks was made: whoever asks opens Settings, which shows it.
    @discardableResult
    func act(on item: SetupItem) -> Bool {
        switch (item, step(of: item)) {
        case (.hooks, .connect), (.codexHooks, .connect): return review(item)
        case (.tmux, .installTmux), (.tmux, .stillInstalling): install()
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
        return false
    }

    private func review(_ item: SetupItem) -> Bool {
        let hasReview: Bool
        if item == .codexHooks {
            sources.codex.reviewHooksInSettings()
            hasReview = sources.codex.hooksReview != nil
            if !hasReview { sources.codex.hooksShownInSettings() }
        } else {
            sources.sessions.reviewHooksInSettings()
            hasReview = sources.sessions.hooksReview != nil
            if !hasReview { sources.sessions.hooksShownInSettings() }
        }
        connectProblems[item] = problem(of: item)
        return hasReview
    }

    private func problem(of item: SetupItem) -> String? {
        switch item {
        case let .hooks(account): sources.sessions.connectProblem(of: account)
        case .codexHooks: sources.codex.hooksError
        default: nil
        }
    }

    /// The files may be in order by now.
    private func planAgain() {
        guard !connectProblems.isEmpty else { return }
        _ = sources.sessions.planReview(.connect)
        _ = sources.codex.planReview(.connect)
        for item in connectProblems.keys { connectProblems[item] = problem(of: item) }
    }

    /// In Terminal, so that one sees what runs.
    private func install() {
        guard let brew = sources.facts.brew() else { return lookForTmux() }
        let since = sources.now()
        (installingSince, canRetry, terminalFailed) = (since, false, false)
        Task { [launcher = sources.launcher] in
            guard await !launcher.open("\(ShellCommand.quoted(brew)) install tmux"), installingSince == since else { return }
            (installingSince, terminalFailed) = (nil, true)
        }
    }

    // MARK: The line, and first run

    /// The line's ×: until something else goes missing, or one of these does again once it was there.
    func hideLine() {
        setHidden(hidden.union(missing.compactMap(\.missingKind)))
    }

    private func forgetFixed() {
        guard !hidden.isEmpty else { return }
        let known = rows.filter { $0.step != .unknown }
        // One of several accounts keeps their kind hidden.
        let fixed = Set(known.flatMap(\.item.kinds)).subtracting(known.compactMap(\.missingKind))
        setHidden(hidden.subtracting(fixed))
    }

    private func setHidden(_ kinds: Set<String>) {
        guard kinds != hidden else { return }
        hidden = kinds
        store.saveSetupHidden(kinds)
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
