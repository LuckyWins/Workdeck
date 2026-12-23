import Foundation

/// The settings and accounts the command changes (CLI settings spec §6.2), through the controllers behind the Settings
/// window, so the window shows every change at once. Files a request would read or write are checked with
/// `LinkedFileRule` first; the window's own review, alerts and sheets are never touched.
final class AppSettingsLink: SettingsControlling {
    static let batteryFloorRefusal = "Use \(AppSettings.thresholdRange.lowerBound)% to \(AppSettings.thresholdRange.upperBound)% in steps of \(AppSettings.thresholdStep)%."
    static let mainIsKept = "The main account can't be removed."
    static let unknownAccount = "There is no account with this name."
    static let unknownProject = "There are no chats in this project."

    private let settings: AppSettings
    private let lid: LidSleepController
    private let claudeCode: ClaudeCodeController
    private let instances: ClaudeInstancesController
    private let codex: CodexController
    private let chats: ChatsController
    private let tmux: any WorkdeckTmuxing
    private let version: String
    private let build: Int

    init(
        settings: AppSettings,
        lid: LidSleepController,
        claudeCode: ClaudeCodeController,
        instances: ClaudeInstancesController,
        codex: CodexController,
        chats: ChatsController,
        tmux: any WorkdeckTmuxing,
        version: String,
        build: Int
    ) {
        self.settings = settings
        self.lid = lid
        self.claudeCode = claudeCode
        self.instances = instances
        self.codex = codex
        self.chats = chats
        self.tmux = tmux
        self.version = version
        self.build = build
    }

    private var home: URL {
        instances.home
    }

    // MARK: Settings

    func report() async -> SettingsReport {
        // The accounts, as the Instances section reads them when it appears; an account file the rule refuses is not
        // read, here or by the refreshes this one starts.
        await instances.refreshAccounts(skipping: unreadAccounts())
        // The emails that go back to the command are read again now, without following a link the rule did not
        // check; one it refuses shows as not signed in.
        let emails = await linkSafeEmails()
        return SettingsReport(
            launchAtLogin: settings.launchAtLogin,
            batteryFloor: settings.batteryThreshold,
            helper: helperReport,
            statusLine: ConnectionReport(connected: claudeCode.limits.isConnected, error: claudeCode.limits.connectError),
            claudeHooks: ConnectionReport(connected: claudeCode.sessions.isHooksConnected, error: claudeCode.sessions.hooksError),
            fetchUsage: claudeCode.settings.fetchFromAPI,
            tmuxChats: claudeCode.settings.runsTerminalChatsInTmux,
            tmuxInstalled: tmux.isAvailable,
            accounts: instances.instances.map { instance in
                AccountReport(
                    name: instance.name,
                    email: emails[instance.name],
                    summary: claudeCode.connectionSummary(for: instance),
                    note: instances.aliasNotes[instance.name],
                    isOn: instances.isOn(instance)
                )
            },
            codexFound: codex.limits.isInstalled,
            codexHooks: ConnectionReport(connected: codex.sessions.isHooksConnected, error: codex.sessions.hooksError),
            version: version,
            build: build
        )
    }

    /// The accounts whose account file the rule refuses, by name.
    private func unreadAccounts() -> Set<String> {
        Set(instances.instances.filter { LinkedFileRule.refusal(for: $0.accountFile, home: home) != nil }.map(\.name))
    }

    /// Each account's email by name, from its account file as `LinkSafeRead` finds it now (spec §6.3, "Check, then
    /// use"), off the main actor; a missing, refused or unreadable file gives none.
    private func linkSafeEmails() async -> [String: String] {
        let home = home
        let files = instances.instances.map { (name: $0.name, file: $0.accountFile) }
        return await Task.detached {
            var emails: [String: String] = [:]
            for (name, file) in files {
                guard case let .bytes(data) = LinkSafeRead.data(at: file, home: home) else { continue }
                emails[name] = InstanceAccountReader.account(from: data)?.email
            }
            return emails
        }.value
    }

    /// The Helper row's four states.
    private var helperReport: HelperReport {
        switch lid.helperStatus {
        case .enabled: HelperReport(state: .approved, message: nil)
        case .requiresApproval: HelperReport(state: .needsApproval, message: nil)
        case .notRegistered: HelperReport(state: .notRegistered, message: nil)
        case .unavailable(let message): HelperReport(state: .unavailable, message: message)
        }
    }

    /// What the window's control does; a value of the wrong kind is a bad request.
    func set(_ setting: LinkSetting, to value: LinkValue) async -> String? {
        switch (setting, value) {
        case (.launchAtLogin, .bool(let on)):
            return settings.setLaunchAtLogin(on)
        case (.batteryFloor, .int(let floor)):
            guard AppSettings.thresholdOptions.contains(floor) else { return Self.batteryFloorRefusal }
            settings.batteryThreshold = floor
            // What the window's `.onChange` of the picker adds.
            lid.scheduleSafeguardCheck()
            return nil
        case (.fetchUsage, .bool(let on)):
            claudeCode.limits.setFetchFromAPI(on)
            return nil
        case (.tmuxChats, .bool(let on)):
            // The window's switch is disabled without tmux; turning it off always works.
            if on, !TmuxSettingText.isEnabled(tmuxAvailable: tmux.isAvailable) {
                return TmuxSettingText.caption(tmuxAvailable: false)
            }
            claudeCode.settings.runsTerminalChatsInTmux = on
            return nil
        case (.launchAtLogin, .int), (.batteryFloor, .bool), (.fetchUsage, .int), (.tmuxChats, .int):
            return AppLinkHandler.badRequest
        }
    }

    // MARK: Reviews

    func review(_ kind: LinkReviewKind, _ action: SettingsReviewAction) -> LinkReviewOutcome {
        if let refusal = linkRefusal(kind) {
            return .failed(refusal)
        }
        return outcome(of: planner(kind).planReview(action), kind, action, changedSinceShown: false)
    }

    /// Writes the plan only when it is still the one shown, whose digest the command sends back; otherwise answers the
    /// new diff, marked as changed since shown.
    func apply(_ kind: LinkReviewKind, _ action: SettingsReviewAction, digest: String) -> LinkReviewOutcome {
        if let refusal = linkRefusal(kind) {
            return .failed(refusal)
        }
        let planner = planner(kind)
        let plan = planner.planReview(action)
        guard case let .changes(changes) = plan, SettingsReviewDigest.digest(changes) == digest else {
            return outcome(of: plan, kind, action, changedSinceShown: true)
        }
        planner.applyReview(action, reviewed: changes)
        return .done
    }

    private func outcome(of plan: ReviewPlan, _ kind: LinkReviewKind, _ action: SettingsReviewAction, changedSinceShown: Bool) -> LinkReviewOutcome {
        switch plan {
        case .changes(let changes):
            if let problem = rereadProblem(changes) {
                return .failed(problem)
            }
            return .review(linkReview(kind, action, changes, changedSinceShown: changedSinceShown))
        case .nothingToWrite:
            planner(kind).settleNothingToWrite(action)
            return .done
        case .failed(let text):
            return .failed(text)
        }
    }

    /// Planning read each file following links, after the rule checked it, so a link put in its way meanwhile could
    /// have given it another file's text (spec §6.3, "Check, then use"). Each file is read again with `LinkSafeRead`:
    /// `nil` when every one still holds exactly the bytes its change was planned from (missing when it was missing),
    /// else the text to answer instead of the diff.
    private func rereadProblem(_ changes: [SettingsChange]) -> String? {
        let home = home
        for change in changes {
            // The planned size first, on the opened file, so a file of another size is never read whole (none for a
            // file that was missing).
            switch LinkSafeRead.data(at: change.url, home: home, size: change.original?.count ?? 0) {
            case .refused(let text):
                return text
            case .missing where change.original == nil:
                continue
            case .bytes(let data) where data == change.original:
                continue
            case .missing, .bytes:
                return LinkSafeRead.changedText(change.url, home: home)
            }
        }
        return nil
    }

    /// The window's diff as the command shows it: masked blocks only, never the file's text or bytes.
    private func linkReview(_ kind: LinkReviewKind, _ action: SettingsReviewAction, _ changes: [SettingsChange], changedSinceShown: Bool) -> LinkReview {
        let windowReview = SettingsReview(kind: kind == .statusLine ? .statusLine : .hooks, action: action, changes: changes)
        return LinkReview(
            kind: kind,
            action: action,
            files: changes.map { change in
                LinkReviewFile(
                    account: change.account,
                    path: LinkedFileRule.displayPath(change.url.path, home: home),
                    blocks: change.blocks,
                    reformatted: change.isReformatted
                )
            },
            explanation: SettingsReviewText.explanation(for: windowReview),
            digest: SettingsReviewDigest.digest(changes),
            changedSinceShown: changedSinceShown
        )
    }

    /// The first file planning would read that `LinkedFileRule` refuses, before any is read.
    private func linkRefusal(_ kind: LinkReviewKind) -> String? {
        firstRefusal(planner(kind).reviewFiles)
    }

    private func firstRefusal(_ urls: [URL]) -> String? {
        let home = home
        for url in urls {
            if let refusal = LinkedFileRule.refusal(for: url, home: home) {
                return refusal
            }
        }
        return nil
    }

    private func planner(_ kind: LinkReviewKind) -> any ReviewPlanning {
        switch kind {
        case .statusLine: claudeCode.limits
        case .claudeHooks: claudeCode.sessions
        case .codexHooks: codex.sessions
        }
    }

    // MARK: Accounts

    /// As the window's Add, without opening Terminal: the command signs in itself (spec §5.4). The files the new
    /// account brings are checked first: its folder, its settings, its account file (read by the answer's report) and
    /// `~/.zshrc`.
    func addAccount(named name: String) async -> Result<String?, SettingsRefusal> {
        if let problem = instances.validate(name) {
            return .failure(SettingsRefusal(text: problem.message))
        }
        let instance = ClaudeInstance.extra(named: name, home: home)
        if let refusal = LinkedFileRule.accountFolderRefusal(instance, home: home)
            ?? firstRefusal([instance.directory.appending(path: "settings.json"), instance.accountFile, instances.aliasFileURL]) {
            return .failure(SettingsRefusal(text: refusal))
        }
        if let problem = Self.realFolderProblem(instance, home: home) {
            return .failure(SettingsRefusal(text: problem))
        }
        // The Claude Code tool takes the account in meanwhile: a move it notices must not read a refused file.
        if let problem = claudeCode.limits.skippingAccounts(unreadAccounts(), { instances.addWithoutSignIn(named: name) }) {
            return .failure(SettingsRefusal(text: problem))
        }
        return .success(instances.aliasNotes[name])
    }

    /// Makes sure `~/.claude-<name>` is a real folder before the window's Add uses it, which would take a link put
    /// there since the check (spec §6.3, "Check, then use"): `mkdir` makes a missing one and never follows a link at
    /// the last part; an existing one must be a folder by `lstat`. `nil` when it is, else the text to answer: a link's
    /// as `LinkedFileRule.accountFolderRefusal` words it, anything else that is not a folder its own.
    static func realFolderProblem(_ instance: ClaudeInstance, home: URL) -> String? {
        let path = instance.directory.path
        guard mkdir(path, 0o700) != 0 else { return nil }
        let failure = errno
        guard failure == EEXIST else {
            return "Could not create \(instance.displayPath(home: home)): \(String(cString: strerror(failure)))."
        }
        var info = stat()
        guard lstat(path, &info) == 0 else {
            // Gone again since `mkdir` found it.
            return LinkSafeRead.changedText(instance.directory, home: home)
        }
        switch info.st_mode & S_IFMT {
        case S_IFDIR:
            return nil
        case S_IFLNK:
            return LinkedFileRule.accountFolderText(instance, home: home)
        default:
            return notAFolderText(instance, home: home)
        }
    }

    /// Why `account-add` does not take a `~/.claude-<name>` that is a file, or anything else but a folder or a link.
    static func notAFolderText(_ instance: ClaudeInstance, home: URL) -> String {
        "\(instance.displayPath(home: home)) is a file, not a folder. Remove it or choose another name."
    }

    /// As the window's Remove; the success value is the alias line Workdeck could not delete, if any.
    func removeAccount(named name: String) -> Result<String?, SettingsRefusal> {
        guard name != ClaudeInstance.mainName else { return .failure(SettingsRefusal(text: Self.mainIsKept)) }
        guard let instance = instances.instances.first(where: { $0.name == name }) else {
            return .failure(SettingsRefusal(text: Self.unknownAccount))
        }
        // Removing disconnects the account's files and edits `~/.zshrc`.
        let files = [instance.directory.appending(path: "settings.json")]
            + (claudeCode.limits.account(named: name)?.connector.reviewFiles ?? [])
            + [instances.aliasFileURL]
        if let refusal = firstRefusal(files) {
            return .failure(SettingsRefusal(text: refusal))
        }
        // The window's alert is the window's: the command shows the line itself.
        let windowLine = instances.aliasLeftBehind
        instances.aliasLeftBehind = nil
        instances.remove(instance)
        let line = instances.aliasLeftBehind
        instances.aliasLeftBehind = windowLine
        return .success(line)
    }

    /// As the Settings window's switch (accounts turned off spec §4): only the set of names that are off changes, and the
    /// app reacts as for the switch. No file is read or written, so no `LinkedFileRule` check is involved. An unknown
    /// name is refused with the name the command sent, which only a valid account name can be (`AppLinkCall.accountPower`).
    func setAccountPower(name: String, on: Bool) -> SettingsRefusal? {
        guard let instance = instances.instances.first(where: { $0.name == name }) else {
            return SettingsRefusal(text: InstanceText.noAccountNamed(name))
        }
        do {
            try instances.setOn(instance, on)
            return nil
        } catch {
            return SettingsRefusal(text: error == .unknown ? InstanceText.noAccountNamed(name) : error.message)
        }
    }

    /// As the Chats window's picker, for a project some account has chats in; an account whose `projects` folder the
    /// rule refuses is not looked in. An account that is off is refused, as the picker never offers one.
    func setDefaultAccount(_ account: String?, forProject project: String) async -> SettingsRefusal? {
        if let account, !instances.instances.contains(where: { $0.name == account }) {
            return SettingsRefusal(text: Self.unknownAccount)
        }
        if let account, !instances.isOn(named: account) {
            return SettingsRefusal(text: InstanceText.turnedOff(account))
        }
        let readable = instances.instances.filter { LinkedFileRule.refusal(for: $0.projectsDirectory, home: home) == nil }
        guard await chats.knowsProject(project, in: Set(readable.map(\.name))) else {
            return SettingsRefusal(text: Self.unknownProject)
        }
        chats.setDefaultAccount(account, forProject: project)
        return nil
    }
}

/// The three review planners as the command uses them (CLI settings spec §6.2).
@MainActor
protocol ReviewPlanning: AnyObject {
    func planReview(_ action: SettingsReviewAction) -> ReviewPlan
    func settleNothingToWrite(_ action: SettingsReviewAction)
    func applyReview(_ action: SettingsReviewAction, reviewed: [SettingsChange])
    var reviewFiles: [URL] { get }
}

extension ClaudeLimitsController: ReviewPlanning {}
extension ClaudeSessionsController: ReviewPlanning {}
extension CodexSessionsController: ReviewPlanning {}
