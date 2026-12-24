import Foundation

nonisolated enum MacsAction: Equatable, Sendable {
    case list
    case invite
    case add
    case remove(name: String)
    /// Anything else after `macs`: how it is used.
    case usage
}

/// What the app said about other Macs, or why it could not be asked.
nonisolated enum MacsLoad: Equatable, Sendable {
    case report(MacsReport)
    case unreachable(String)

    var report: MacsReport? {
        if case .report(let report) = self { report } else { nil }
    }
}

/// The list after a request, with a line to show beside it.
nonisolated struct MacsAnswer: Equatable, Sendable {
    var report: MacsReport
    var note: String?
}

/// A Mac to add. The descriptions name nothing: `target` may be an invitation, and the password is one.
nonisolated struct MacToAdd: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    /// An invitation, `user@host` or a candidate's ID.
    var target: String
    /// As it is called until it is added.
    var name: String
    var user: String?
    var password: String?

    var description: String { "MacToAdd" }
    var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
}

extension AppLinkClient {
    /// Workdeck there may have to start first, for which the app waits up to 60 s each time: at an invitation's four addresses
    /// at most, then for the pairing, then for the first link.
    nonisolated static let macAddTimeout: Duration = .seconds(6 * 60)
}

extension AppLinking {
    /// One request about other Macs. Names are other Macs' own, so their control characters go here.
    func macs(_ request: AppLinkRequest, _ mac: MacCall? = nil) async -> Result<MacsAnswer, AppLinkError> {
        let timeout = request == .macAdd ? AppLinkClient.macAddTimeout : AppLinkClient.macTimeout
        return await sendOffMainActor(AppLinkCall(request: request, mac: mac), timeout: timeout).flatMap { response in
            guard let report = response.macs else { return .failure(.failed("Workdeck's answer was unreadable.")) }
            return .success(MacsAnswer(report: report.sanitized, note: response.note.map(CLIText.sanitized)))
        }
    }

    func addMac(_ mac: MacToAdd) async -> Result<MacsAnswer, AppLinkError> {
        let answer = await macs(.macAdd, MacCall(target: mac.target, user: mac.user, password: mac.password))
        // Once the new key has worked there, the app adds the Mac though nobody waits.
        return answer == .failure(AppLinkClient.timedOut) ? .failure(.failed(CLIMacs.mayBeAdded)) : answer
    }
}

private nonisolated extension MacsReport {
    var sanitized: MacsReport {
        func rows(_ rows: [Row]) -> [Row] {
            rows.map {
                Row(id: $0.id, name: CLIText.sanitized($0.name), shortName: $0.shortName.map(CLIText.sanitized), state: CLIText.sanitized($0.state),
                    isConnected: $0.isConnected, since: $0.since)
            }
        }
        var report = self
        (report.visitors, report.macs) = (rows(visitors), rows(macs))
        report.invitation?.text = CLIText.sanitized(invitation?.text ?? "")
        report.candidates = candidates.map {
            MacCandidate(id: $0.id, name: CLIText.sanitized($0.name), detail: CLIText.sanitized($0.detail), kind: $0.kind)
        }
        return report
    }
}

/// `workdeck macs` (other Macs spec §5). All of it goes through the app, which is started when it does not run.
struct CLIMacs {
    nonisolated static let visitorsTitle = "See this one"
    nonisolated static let seenTitle = "Seen from here"
    nonisolated static let notAnAddress = "This is neither an invitation nor user@host."
    nonisolated static let mayBeAdded = "Workdeck didn't answer in time. The Mac may still be added: look in the list before you try again."
    nonisolated static let onlyTrusted = "Used once, not saved. First time on this Mac: sign in only on a network you trust."
    nonisolated static let usage = """
        Usage:
          workdeck macs                  Other Macs: those that see this one, those seen from here
          workdeck macs invite           Let another Mac see this one
          workdeck macs add              See another Mac from here
          workdeck macs remove NAME

        """

    let environment: CLIEnvironment
    let link: any AppLinking
    let questions: any TerminalAsking
    let streams: CLIStreams
    var calendar = Calendar.current

    func run(_ action: MacsAction) async -> CLIResult {
        if action == .usage { return CLIResult(out: "", err: Self.usage, code: 2) }
        if action == .add, !questions.isTerminal { return failed("workdeck macs add needs a terminal.", code: 2) }
        let err = streams.err
        // Before anything is typed: with no one logged in at the Mac's screen nothing can be added.
        if case .failure(let error) = link.ensureApp(starting: { err(TmuxRunner.startingApp + "\n") }) { return failed(error.message) }
        return switch action {
        case .list: await result(of: .macs) { list($0.report) }
        case .invite: await result(of: .macInvite) { invitation($0) }
        case .add: await add()
        case .remove(let name): await remove(name)
        case .usage: failed("", code: 2)
        }
    }

    private func failed(_ text: String, code: Int32 = 1) -> CLIResult { CLIResult(out: "", err: text + "\n", code: code) }

    private func result(of request: AppLinkRequest, _ text: (MacsAnswer) -> CLIResult) async -> CLIResult {
        switch await link.macs(request) {
        case .success(let answer): text(answer)
        case .failure(let error): failed(error.message)
        }
    }

    private func styled(_ spans: [StyledSpan]) -> String {
        ANSI.encode(StyledLine(spans), mode: environment.isTerminal ? ColorMode.from(environment.variables) : .none)
    }

    /// At once, where someone reads it: a question stands before its answer.
    private func say(_ text: String) { (environment.isTerminal ? streams.out : streams.err)(text) }

    // MARK: The list and an invitation

    private func list(_ report: MacsReport) -> CLIResult {
        let lists = [(Self.visitorsTitle, report.visitors), (Self.seenTitle, report.macs)]
        let lines: [String]
        if environment.isTerminal {
            let names = lists.flatMap(\.1).map { CLIText.displayWidth($0.names) }.max() ?? 0
            let states = max(12, lists.flatMap(\.1).map { CLIText.displayWidth($0.state) }.max() ?? 0)
            lines = lists.flatMap { title, rows in
                [title] + (rows.isEmpty ? ["  None."] : rows.map { row in
                    let detail = MacsScreen.detail(row, now: environment.now(), calendar: calendar)
                    return styled(ScreenParts.trimmed([
                        StyledSpan("  " + CLIText.padded(row.names, to: names + 3)),
                        StyledSpan(row.state, row.isConnected ? .level(.normal) : .dim),
                        ScreenParts.spaces(states + 2 - CLIText.displayWidth(row.state)), StyledSpan(detail),
                    ]))
                })
            }
        } else {
            lines = lists.flatMap { title, rows in
                rows.map { row in
                    // The short name last, so that the others stay where they were.
                    ([title, row.name, row.state, MacsScreen.detail(row, now: environment.now(), calendar: calendar)] + (row.shortName.map { [$0] } ?? []))
                        .joined(separator: "\t")
                }
            }
        }
        return CLIResult(out: lines.map { $0 + "\n" }.joined(), err: "", code: 0)
    }

    private func invitation(_ answer: MacsAnswer) -> CLIResult {
        guard let invitation = answer.report.invitation else { return failed("Workdeck's answer was unreadable.") }
        let hint = "Works once, for 10 minutes. Paste it in Add a Mac on the other Mac."
        return CLIResult(out: invitation.text + "\n" + (environment.isTerminal ? styled([StyledSpan(hint, .dim)]) + "\n" : ""),
                         err: answer.note.map { $0 + "\n" } ?? "", code: 0)
    }

    // MARK: Adding

    private func secret(_ question: String, isUnfinished: (String) -> Bool = { _ in false }) -> String? {
        say(question + " " + styled([StyledSpan("(not shown)", .dim)]))
        defer { say("\n") }
        return questions.secret(isUnfinished: isUnfinished).flatMap { $0.isEmpty ? nil : $0 }
    }

    private func add() async -> CLIResult {
        // Until the answer: a password typed before its question would show, or be the shell's.
        questions.hide()
        defer { questions.show() }
        guard let line = secret("Invitation or user@host:", isUnfinished: { MacLine($0) == .unusable(MacLine.incomplete) }) else {
            return failed("Nothing was added.")
        }
        var mac = MacToAdd(target: line.filter { !$0.isWhitespace }, name: "")
        switch MacLine(line) {
        case .invitation: break
        case .unusable(let text): return failed(text)
        case .address(let user, _): mac.user = user
        case .other: return failed(Self.notAnAddress)
        }
        var answer = await link.addMac(mac)
        if answer == .failure(.failed(AppLink.needsPassword)) {
            if mac.user == nil {
                say(MacsText.userHint + "\n")
                repeat {
                    if let problem = mac.user.flatMap(MacsText.userProblem) { say(problem + "\n") }
                    say("User name: ")
                    mac.user = questions.line()?.trimmingCharacters(in: .whitespaces)
                } while mac.user.flatMap(MacsText.userProblem) != nil
            }
            guard mac.user?.isEmpty == false else { return failed("Nothing was added.") }
            say(styled([StyledSpan(Self.onlyTrusted, .dim)]) + "\n")
            guard let password = secret("Password:") else { return failed("Nothing was added.") }
            mac.password = password
            answer = await link.addMac(mac)
            mac.password = nil
        }
        return switch answer {
        case .success(let answer): CLIResult(out: (answer.note ?? "Added.") + "\n", err: "", code: 0)
        case .failure(let error): failed(error.message)
        }
    }

    // MARK: Removing

    /// Those with exactly this name, their own or the short one here, else the only Mac of which one is it but for the case.
    nonisolated static func matches(_ name: String, in report: MacsReport) -> [MacsReport.Row] {
        let rows = report.visitors + report.macs
        func names(_ row: MacsReport.Row) -> [String] { [row.name] + (row.shortName.map { [$0] } ?? []) }
        let exact = rows.filter { names($0).contains(name) }
        guard exact.isEmpty else { return exact }
        let close = rows.filter { names($0).contains { $0.compare(name, options: .caseInsensitive) == .orderedSame } }
        return isOneMac(close) ? close : []
    }

    /// Whether they are one Mac's, whichever lists they are in.
    private nonisolated static func isOneMac(_ rows: [MacsReport.Row]) -> Bool {
        Set(rows.map { MacsReport.Row.read($0.id)?.mac.text ?? $0.id }).count == 1
    }

    /// What removing it means, as the card and Settings say it.
    nonisolated static func removal(of row: MacsReport.Row) -> String {
        guard row.isSeen else { return "\(row.name) will no longer see this Mac's chats." }
        if row.isConnected { return "Its chats leave this Mac, and this Mac's key is taken out there. Chats there keep running." }
        let leaves = "Its chats leave this Mac. Chats there keep running."
        let isGone = row.state == MacsText.state(.offline(.removedThere, since: nil), now: Date())
        return isGone ? leaves : leaves + "\n" + MacsReport.keyStays(row.name)
    }

    private func remove(_ name: String) async -> CLIResult {
        let report: MacsReport
        switch await link.macs(.macs) {
        case .success(let answer): report = answer.report
        case .failure(let error): return failed(error.message)
        }
        let rows = Self.matches(CLIText.sanitized(name), in: report)
        guard !rows.isEmpty else { return failed("No Mac named \"\(CLIText.sanitized(name))\". See workdeck macs.") }
        // Nothing here tells them apart. One that sees this Mac and is seen from here is asked about for each.
        guard Self.isOneMac(rows) else {
            return failed("Two Macs are named \"\(CLIText.sanitized(name))\". Remove one in Workdeck's Settings or workdeck /macs.")
        }
        for row in rows {
            say(Self.removal(of: row) + "\nRemove \(row.names)? [y/N] ")
            guard let answer = questions.line(), ["y", "yes"].contains(answer.trimmingCharacters(in: .whitespaces).lowercased()) else { continue }
            switch await link.macs(.macRemove, MacCall(id: row.id)) {
            // What stays there was said before, unless the Mac there did not answer now.
            case .success(let answer): say("Removed.\n" + (row.isConnected ? answer.note.map { $0 + "\n" } ?? "" : ""))
            case .failure(let error): return failed(error.message)
            }
        }
        return CLIResult(out: "", err: "", code: 0)
    }
}
