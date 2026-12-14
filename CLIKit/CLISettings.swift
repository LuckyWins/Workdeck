import Foundation

/// What the app said about its settings and accounts (settings spec §5.1), or why it could not be asked.
nonisolated enum SettingsLoad: Equatable, Sendable {
    case report(SettingsReport)
    /// The app could not be started or reached, answered something unreadable, or is older than the command.
    case unreachable(String)

    var report: SettingsReport? {
        if case .report(let report) = self { return report }
        return nil
    }
}

/// The settings requests `/settings` sends over the app link (settings spec §6.2). Each starts the app first when it
/// is not running (§5.7), as the tmux path does.
nonisolated enum CLISettings {
    /// A running app that answers a new request with `Unknown request.` is older than the command (§5.7).
    static let olderApp = "This Workdeck is older than the workdeck command. Restart Workdeck, then try again."

    /// An app link failure as `/settings` says it: an older app's `Unknown request.` becomes `olderApp`.
    static func message(_ error: AppLinkError) -> String {
        error == .failed(AppLink.unknownRequest) ? olderApp : error.message
    }

    /// The settings an answer carries; one without them is unreadable.
    static func load(_ result: Result<AppLinkResponse, AppLinkError>) -> SettingsLoad {
        switch result {
        case .success(let response):
            guard let report = response.settings else { return .unreachable("Workdeck's answer was unreadable.") }
            return .report(report)
        case .failure(let error):
            return .unreachable(message(error))
        }
    }
}

/// What `review` and `apply` answered (settings spec §6.2).
nonisolated enum ReviewResult: Equatable, Sendable {
    /// The diff to show; after `apply`, a new one because a file changed since the first was shown.
    case review(LinkReview)
    /// Nothing to write, or written: the settings as they are now.
    case done(SettingsLoad)
    /// Planning failed or the request was refused: the text for the row.
    case failed(String)
}

extension CLISettings {
    nonisolated static func reviewResult(_ result: Result<AppLinkResponse, AppLinkError>) -> ReviewResult {
        switch result {
        case .success(let response):
            if let review = response.review { return .review(review) }
            if let report = response.settings { return .done(.report(report)) }
            return .failed("Workdeck's answer was unreadable.")
        case .failure(let error):
            return .failed(message(error))
        }
    }
}

/// What `account-add` and `account-remove` answered (settings spec §5.4).
nonisolated struct AccountChange: Equatable, Sendable {
    /// The settings the app answered with, or read again after a refusal.
    var settings: SettingsLoad
    /// The answer's note: after `account-add` the account's alias note (the report has it under the account too),
    /// after `account-remove` the alias line Workdeck could not delete from `~/.zshrc`.
    var note: String?
    /// Why the app refused, for the screen.
    var refusal: String?
}

extension AppLinkClient {
    /// `settings`, `set`, `review` and `apply` (Ruling R2): the app refreshes the accounts' emails before it answers.
    nonisolated static let settingsTimeout: Duration = .seconds(10)
    /// `account-add` and `account-remove` (Ruling R2): they edit `~/.zshrc` and connect or disconnect the account.
    nonisolated static let accountTimeout: Duration = .seconds(15)
    /// `default-account`: the app may scan every chat first to check the project.
    nonisolated static let defaultAccountTimeout: Duration = .seconds(30)
}

extension AppLinking {
    /// `ensureApp` on a dispatch queue when the link is the real client, which may wait seconds for the app to start;
    /// `starting` runs there, just before the app is started. A link of tests answers where it is.
    func ensureAppOffMainActor(starting: @escaping @Sendable () -> Void) async -> Result<Void, AppLinkError> {
        if let client = self as? AppLinkClient {
            return await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(returning: client.ensureApp(starting: starting))
                }
            }
        }
        return ensureApp(starting: starting)
    }

    /// The settings and accounts by a `settings` request, starting the app first when it is not running; `starting`
    /// runs just before it is started, from any thread.
    func settingsReport(starting: @escaping @Sendable () -> Void = {}) async -> SettingsLoad {
        if case .failure(let error) = await ensureAppOffMainActor(starting: starting) {
            return .unreachable(CLISettings.message(error))
        }
        return CLISettings.load(await sendOffMainActor(AppLinkCall(.settings), timeout: AppLinkClient.settingsTimeout))
    }

    /// Changes `setting` as the window's control does, then the settings the app answers with. A refusal (or a
    /// request that failed midway) is followed by a `settings` read, so the screen never claims what did not change,
    /// and comes back as the text to show under the row.
    func set(_ setting: LinkSetting, to value: LinkValue,
             starting: @escaping @Sendable () -> Void = {}) async -> (SettingsLoad, String?) {
        if case .failure(let error) = await ensureAppOffMainActor(starting: starting) {
            return (.unreachable(CLISettings.message(error)), nil)
        }
        let call = AppLinkCall(request: .set, setting: setting, value: value)
        switch await sendOffMainActor(call, timeout: AppLinkClient.settingsTimeout) {
        case .success(let response):
            if let report = response.settings { return (.report(report), nil) }
            return (await settingsReport(), nil)
        case .failure(let error) where error == .notRunning || error == .failed(AppLink.unknownRequest):
            return (.unreachable(CLISettings.message(error)), nil)
        case .failure(let error):
            return (await settingsReport(), error.message)
        }
    }

    /// The diff of connecting or disconnecting `kind`, starting the app first when it is not running.
    func review(_ kind: LinkReviewKind, _ action: SettingsReviewAction,
                starting: @escaping @Sendable () -> Void = {}) async -> ReviewResult {
        if case .failure(let error) = await ensureAppOffMainActor(starting: starting) {
            return .failed(CLISettings.message(error))
        }
        let call = AppLinkCall(request: .review, kind: kind, action: action)
        return CLISettings.reviewResult(await sendOffMainActor(call, timeout: AppLinkClient.settingsTimeout))
    }

    /// Writes what `review` showed: the app checks the digest, and answers with a new diff when a file changed since.
    func apply(_ review: LinkReview) async -> ReviewResult {
        let call = AppLinkCall(request: .apply, kind: review.kind, action: review.action, digest: review.digest)
        return CLISettings.reviewResult(await sendOffMainActor(call, timeout: AppLinkClient.settingsTimeout))
    }

    /// Adds the account `name` as the window's Add does, without opening Terminal: the folder, the alias, the
    /// connections. The answer's note is the alias note.
    func addAccount(_ name: String, starting: @escaping @Sendable () -> Void = {}) async -> AccountChange {
        await changeAccount(AppLinkCall(request: .accountAdd, name: name), starting: starting)
    }

    /// Removes the account `name` as the window's Remove does; the answer's note is the alias line left behind.
    func removeAccount(_ name: String, starting: @escaping @Sendable () -> Void = {}) async -> AccountChange {
        await changeAccount(AppLinkCall(request: .accountRemove, name: name), starting: starting)
    }

    /// Sets the Default Account of the project with this directory name to `account`, or clears it with `nil`, as the
    /// window's picker does. Returns why it did not change, for the view's message line; `nil` when it did. Control
    /// characters of the app's text are removed.
    func setDefaultAccount(project: String, account: String?,
                           starting: @escaping @Sendable () -> Void = {}) async -> String? {
        if case .failure(let error) = await ensureAppOffMainActor(starting: starting) {
            return CLIText.sanitized(CLISettings.message(error))
        }
        let call = AppLinkCall(request: .defaultAccount, project: project, account: account)
        switch await sendOffMainActor(call, timeout: AppLinkClient.defaultAccountTimeout) {
        case .success: return nil
        case .failure(let error): return CLIText.sanitized(CLISettings.message(error))
        }
    }

    /// As `set`: a refusal, or a request that failed midway, is followed by a `settings` read, so the screen never
    /// claims what did not change.
    private func changeAccount(_ call: AppLinkCall, starting: @escaping @Sendable () -> Void) async -> AccountChange {
        if case .failure(let error) = await ensureAppOffMainActor(starting: starting) {
            return AccountChange(settings: .unreachable(CLISettings.message(error)))
        }
        switch await sendOffMainActor(call, timeout: AppLinkClient.accountTimeout) {
        case .success(let response):
            let note = response.note.flatMap { $0.isEmpty ? nil : $0 }
            if let report = response.settings { return AccountChange(settings: .report(report), note: note) }
            return AccountChange(settings: await settingsReport(), note: note)
        case .failure(let error) where error == .notRunning || error == .failed(AppLink.unknownRequest):
            return AccountChange(settings: .unreachable(CLISettings.message(error)))
        case .failure(let error):
            return AccountChange(settings: await settingsReport(), refusal: error.message)
        }
    }
}
