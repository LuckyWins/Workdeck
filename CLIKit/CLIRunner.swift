import Foundation

/// What `workdeck` prints and the code it exits with: 0 done, 1 failed, 2 wrong usage.
nonisolated struct CLIResult: Equatable, Sendable {
    var out: String
    var err: String
    var code: Int32

    /// The account a typed name means: account names are lowercase (`InstanceNameError.check`), so `Work` is `work`.
    static func accountName(_ typed: String) -> String {
        typed.lowercased()
    }

    /// `noAccount(name, in: instances)` naming it as typed, or `nil` when an instance has the name (case ignored).
    static func unknownAccount(_ name: String, in instances: [ClaudeInstance]) -> CLIResult? {
        instances.contains { $0.name == accountName(name) } ? nil : noAccount(name, in: instances)
    }

    /// `<name> is turned off. Turn it on in Workdeck's Settings or workdeck /settings.` on stderr with 1, the name
    /// sanitized.
    static func turnedOff(_ name: String) -> CLIResult {
        CLIResult(out: "", err: InstanceText.turnedOff(CLIText.sanitized(name)) + "\n", code: 1)
    }

    /// `turnedOff(name)` when the typed account is one that is off (case ignored), else `nil`.
    @MainActor static func accountOff(_ name: String, in store: ClaudeInstanceStore) -> CLIResult? {
        let name = accountName(name)
        return store.isOn(name) ? nil : turnedOff(name)
    }

    /// `No account named "x". Accounts: main, work.` on stderr with 1, the names sanitized.
    static func noAccount(_ name: String, in instances: [ClaudeInstance]) -> CLIResult {
        let known = instances.map { CLIText.sanitized($0.name) }.joined(separator: ", ")
        return CLIResult(out: "", err: "No account named \"\(CLIText.sanitized(name))\". Accounts: \(known).\n", code: 1)
    }
}

/// What `workdeck` writes at once while it runs, before a chat takes the terminal: the detach line on stdout, the SSH
/// warning on stderr. Everything else is in the `CLIResult`, printed when it ends.
struct CLIStreams {
    var out: (String) -> Void
    var err: (String) -> Void

    static var standard: CLIStreams {
        CLIStreams(
            out: { try? FileHandle.standardOutput.write(contentsOf: Data($0.utf8)) },
            err: { try? FileHandle.standardError.write(contentsOf: Data($0.utf8)) }
        )
    }
}

/// The logic of `workdeck`, kept here so it is unit-testable from the app's tests.
enum CLIRunner {
    /// `updates` runs the app's `install.sh`; tests give a fake.
    static func run(_ arguments: [String], environment: CLIEnvironment, launcher: ClaudeLaunching = HereLauncher(),
                    appLink: (any AppLinking)? = nil, updates: (any UpdateScriptRunning)? = nil,
                    questions: any TerminalAsking = TerminalQuestions(),
                    streams: CLIStreams = .standard) async -> CLIResult {
        let updates = updates ?? SystemUpdateScript(variables: environment.variables)
        switch CLICommand.parse(arguments) {
        case .failure(let error):
            return CLIResult(out: "", err: error.message + "\n", code: 2)
        case .success(.help):
            return CLIResult(out: CLIHelp.text, err: "", code: 0)
        case .success(.interactive):
            // The view draws on a terminal; without one it is wrong usage.
            guard environment.isTerminal else { return CLIResult(out: CLIHelp.text, err: "", code: 2) }
            TerminalRestore.install()
            let loop = InteractiveLoop(environment: environment, terminal: SystemTerminal(), launcher: launcher,
                                       updates: updates)
            let code = await loop.run()
            guard loop.installsUpdate else { return CLIResult(out: "", err: "", code: code) }
            // `/update` was confirmed: the view is gone and the terminal is the shell's again; it does not come back,
            // since its own code is replaced (settings spec §5.6).
            let result = CLIUpdate.run(environment, runner: updates, streams: streams)
            return CLIResult(out: result.out, err: result.err, code: result.code)
        case .success(.sessions):
            let lines = CLISessions.lines(CLISessions.live(in: environment), now: environment.now())
            return CLIResult(out: lines.joined(separator: "\n") + "\n", err: "", code: 0)
        case .success(.chats(let all, let account)):
            return await CLIChats.run(all: all, account: account, environment: environment)
        case .success(.resume(let id, let account, let force, let here)):
            return await CLIResume.resume(id: id, account: account, force: force, here: here, environment: environment,
                                          launcher: launcher, appLink: appLink, streams: streams)
        case .success(.new(let folder, let account, let here)):
            return await CLIResume.new(folder: folder, account: account, here: here, environment: environment,
                                       launcher: launcher, appLink: appLink, streams: streams)
        case .success(.attach(let id)):
            return CLIResume.attach(id: id, environment: environment, launcher: launcher, appLink: appLink, streams: streams)
        case .success(.attachSession(let name)):
            return CLIResume.attach(session: name, environment: environment, launcher: launcher, appLink: appLink,
                                    streams: streams)
        case .success(.end(let id, let yes)):
            return await CLIEnd.run(id: id, yes: yes, environment: environment, launcher: launcher, appLink: appLink, streams: streams)
        case .success(.lid(let action, let yes)):
            return CLILid.run(action, yes: yes, environment: environment, appLink: appLink)
        case .success(.macs(let action)):
            let macs = CLIMacs(environment: environment, link: appLink ?? AppLinkClient.standard(environment), questions: questions, streams: streams)
            return await macs.run(action)
        case .success(.update):
            let result = CLIUpdate.run(environment, runner: updates, streams: streams)
            return CLIResult(out: result.out, err: result.err, code: result.code)
        case .success(.remote(let arguments)):
            return CLIResult(out: "", err: "", code: RemoteRunner(arguments, environment: environment).run())
        case .success(.limits):
            let lines = CLILimits.lines(CLILimits.blocks(in: environment), now: environment.now())
            return CLIResult(out: lines.joined(separator: "\n") + "\n", err: "", code: 0)
        }
    }
}
