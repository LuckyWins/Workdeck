import Foundation
import Testing
@testable import Workdeck

/// `workdeck update` and `/update`'s check (settings spec §5.6, §7), with a fake script: `install.sh` never runs, the
/// feed is never read and `/Applications` is never written.
@MainActor
struct CLIUpdateTests {
    private let applications = URL(filePath: "/Applications/Workdeck.app")
    private var script: URL { applications.appending(path: "Contents/Resources/install.sh") }

    /// `workdeck` inside `/Applications/Workdeck.app`, version 1.8.0 (build 141).
    private func environment() -> CLIEnvironment {
        var environment = CLIEnvironment.test()
        environment.appBundle = applications
        environment.appVersion = "1.8.0"
        environment.appBuild = 141
        return environment
    }

    private func decide(_ check: UpdateCheck, version: String = "1.8.0", build: Int = 141) -> UpdateDecision {
        CLIUpdate.decide(check, installedVersion: version, installedBuild: build)
    }

    /// `workdeck update` with `runner`, what it prints at once (before the script's own lines) in `log`.
    private func update(_ runner: FakeUpdateScript, environment: CLIEnvironment? = nil,
                        log: UpdateEventLog = UpdateEventLog()) async -> CLIResult {
        await CLIRunner.run(["update"], environment: environment ?? self.environment(), updates: runner,
                            streams: CLIStreams(out: { log.append($0) }, err: { log.append("err " + $0) }))
    }

    /// `Checking for updates…` as printed to a terminal with 256 colors (`CLIEnvironment.test()`): dim.
    private let checkingLine = "\u{1B}[38;5;245mChecking for updates…\u{1B}[0m\n"

    @Test func aNewerFeedBuildOffersIt() {
        #expect(decide(.newest(version: "1.9.0", build: 142)) == .offer(from: "1.8.0", to: "1.9.0"))
    }

    /// A `make install` build is newer than the feed's release: nothing to install (plan Review Focus 5).
    @Test func aNewerInstalledBuildIsUpToDate() async {
        #expect(decide(.newest(version: "1.8.0", build: 141), version: "1.9.0", build: 150) == .upToDate("1.9.0"))
        var environment = environment()
        environment.appVersion = "1.9.0"
        environment.appBuild = 150
        let runner = FakeUpdateScript(.newest(version: "1.8.0", build: 141))
        let result = await update(runner, environment: environment)
        #expect(result == CLIResult(out: "Workdeck 1.9.0 is up to date.\n", err: "", code: 0))
        #expect(runner.installed.isEmpty)
    }

    @Test func theSameBuildIsUpToDate() {
        #expect(decide(.newest(version: "1.8.0", build: 141)) == .upToDate("1.8.0"))
    }

    /// The script's own sentence, as it says it, without what the feed could hide in it.
    @Test func doesNotFitIsRefusedWithTheScriptsText() {
        let text = "Workdeck 1.9.0 needs macOS 27.0 or later (this Mac has 26.1)."
        #expect(decide(.doesNotFit(text)) == .refused(text))
        #expect(decide(.doesNotFit("Workdeck 1.9\u{1B}[2J needs macOS 27.0 or later (this Mac has 26.1)."))
            == .refused("Workdeck 1.9[2J needs macOS 27.0 or later (this Mac has 26.1)."))
        // A version from the feed is shown without control characters too.
        #expect(decide(.newest(version: "1.9\u{1B}[2J", build: 142)) == .offer(from: "1.8.0", to: "1.9[2J"))
    }

    @Test func aFeedFailureIsCouldntCheck() {
        #expect(decide(.failed("Could not download the release information. Check the connection and try again."))
            == .refused("Couldn't check for updates: Could not download the release information. Check the connection and try again."))
        #expect(decide(.failed("bash couldn't be started")) == .refused("Couldn't check for updates: bash couldn't be started."))
    }

    /// Only the copy the script replaces: another copy, or a link to one, says where it is; outside an app it says so.
    @Test func onlyTheApplicationsCopyUpdates() throws {
        #expect(CLIUpdate.script(in: applications) == .success(script))
        let other = makeTemporaryDirectory().appending(path: "Build/Workdeck.app")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        let belongs = "This workdeck belongs to \(other.resolvingSymlinksInPath().path). Update the copy in /Applications, or build this one again."
        #expect(CLIUpdate.script(in: other) == .failure(UpdateRefusal(message: belongs)))
        let link = makeTemporaryDirectory().appending(path: "Workdeck.app")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: other)
        #expect(CLIUpdate.script(in: link) == .failure(UpdateRefusal(message: belongs)))
        #expect(CLIUpdate.script(in: nil) == .failure(UpdateRefusal(message: AppLinkError.appNotFound.message)))
    }

    /// 0 up to date and installed; 1 when the install fails, the release does not fit, the feed cannot be read or this
    /// is not the copy in `/Applications`. A dim line says it checks before the feed is read, and the line before the
    /// install is printed before the script's own lines.
    @Test func updateCommandExitCodes() async {
        let checkedLog = UpdateEventLog()
        let upToDate = FakeUpdateScript(.newest(version: "1.8.0", build: 141), log: checkedLog)
        #expect(await update(upToDate, log: checkedLog) == CLIResult(out: "Workdeck 1.8.0 is up to date.\n", err: "", code: 0))
        #expect(checkedLog.all == [checkingLine, "check"])
        #expect(upToDate.checkedScripts == [script])
        #expect(upToDate.installed.isEmpty)

        let log = UpdateEventLog()
        let installs = FakeUpdateScript(.newest(version: "1.9.0", build: 142), log: log)
        #expect(await update(installs, log: log) == CLIResult(out: "", err: "", code: 0))
        #expect(log.all == [checkingLine, "check", "Updating Workdeck 1.8.0 → 1.9.0…\n", "install"])
        #expect(installs.installed == [script])

        let failing = FakeUpdateScript(.newest(version: "1.9.0", build: 142), installStatus: 1)
        #expect(await update(failing).code == 1)
        #expect(failing.installed == [script])
        #expect(await update(FakeUpdateScript(.newest(version: "1.9.0", build: 142), installStatus: 130)).code == 1)

        let tooNew = FakeUpdateScript(.doesNotFit("Workdeck 1.9.0 needs macOS 27.0 or later (this Mac has 26.1)."))
        #expect(await update(tooNew)
            == CLIResult(out: "", err: "Workdeck 1.9.0 needs macOS 27.0 or later (this Mac has 26.1).\n", code: 1))
        #expect(tooNew.installed.isEmpty)

        let offline = FakeUpdateScript(.failed("bash couldn't be started"))
        #expect(await update(offline) == CLIResult(out: "", err: "Couldn't check for updates: bash couldn't be started.\n", code: 1))

        var elsewhere = environment()
        elsewhere.appBundle = nil
        let uncheckedLog = UpdateEventLog()
        let unchecked = FakeUpdateScript(.newest(version: "1.9.0", build: 142), log: uncheckedLog)
        #expect(await update(unchecked, environment: elsewhere, log: uncheckedLog)
            == CLIResult(out: "", err: AppLinkError.appNotFound.message + "\n", code: 1))
        // Nothing to check here: no line says it checks.
        #expect(uncheckedLog.all.isEmpty)
        #expect(unchecked.installed.isEmpty)
    }

    /// Piped, the checking line carries no color codes.
    @Test func thePipedCheckingLineIsPlain() async {
        var piped = environment()
        piped.isTerminal = false
        let log = UpdateEventLog()
        #expect(await update(FakeUpdateScript(.newest(version: "1.8.0", build: 141)), environment: piped, log: log).code == 0)
        #expect(log.all == ["Checking for updates…\n"])
    }

    @Test func helpListsUpdate() {
        #expect(CLIHelp.text.contains("""
              workdeck lid [on|off|status] [--yes]
              workdeck macs [invite|add|remove NAME]
              workdeck update                Install the newest Workdeck

            """))
        #expect(CLICommand.parse(["update"]) == .success(.update))
        #expect(CLICommand.parse(["update", "--help"]) == .success(.help))
        #expect(CLICommand.parse(["update", "now"])
            == .failure(CLIUsageError(message: "Unexpected argument \"now\" for update. See workdeck --help.")))
        #expect(CLICommand.parse(["update", "--yes"])
            == .failure(CLIUsageError(message: "Unknown option \"--yes\" for update. See workdeck --help.")))
    }

    // MARK: The real script's answers

    /// `install.sh --check` exits 0 with `<version> <build>`, 1 with the refusal, 2 when the feed cannot be read; its
    /// errors start with `Error: ` on a pipe.
    @Test func theChecksAnswerIsRead() {
        #expect(UpdateCheck.read(status: 0, out: "1.9.0 142\n", err: "") == .newest(version: "1.9.0", build: 142))
        #expect(UpdateCheck.read(status: 1, out: "", err: "Error: Workdeck 1.9.0 needs macOS 27.0 or later (this Mac has 26.1).\n")
            == .doesNotFit("Workdeck 1.9.0 needs macOS 27.0 or later (this Mac has 26.1)."))
        #expect(UpdateCheck.read(status: 2, out: "", err: "Error: The release information has no download.\n")
            == .failed("The release information has no download."))
        #expect(UpdateCheck.read(status: 0, out: "1.9.0\n", err: "") == .failed(UpdateCheck.unreadable))
        #expect(UpdateCheck.read(status: 0, out: "1.9.0 next\n", err: "") == .failed(UpdateCheck.unreadable))
        #expect(UpdateCheck.read(status: 127, out: "", err: "") == .failed("the update script ended with status 127"))
    }

    /// The script installs where the feed says, into `/Applications`: no `WORKDECK_*` testing variable reaches it.
    @Test func workdeckVariablesNeverReachTheScript() {
        let variables = ["HOME": "/Users/me", "PATH": "/usr/bin", "WORKDECK_INSTALL_DIR": "/tmp/x",
                         "WORKDECK_APPCAST_URL": "file:///tmp/feed.xml", "TERM": "xterm-256color"]
        #expect(SystemUpdateScript.scriptEnvironment(variables) == ["HOME": "/Users/me", "PATH": "/usr/bin", "TERM": "xterm-256color"])
        #expect(SystemUpdateScript.installArguments(script, variables: variables) == [
            "/usr/bin/env", "-u", "WORKDECK_APPCAST_URL", "-u", "WORKDECK_INSTALL_DIR", "/bin/bash", script.path,
        ])
        #expect(SystemUpdateScript.installArguments(script, variables: [:]) == ["/usr/bin/env", "/bin/bash", script.path])
    }

    @Test func theVersionComesFromTheAppsInfoPlist() throws {
        let bundle = makeTemporaryDirectory().appending(path: "Workdeck.app")
        try FileManager.default.createDirectory(at: bundle.appending(path: "Contents"), withIntermediateDirectories: true)
        let plist: [String: Any] = ["CFBundleShortVersionString": "1.8.0", "CFBundleVersion": "141"]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: bundle.appending(path: "Contents/Info.plist"))
        let info = CLIEnvironment.appInfo(of: bundle)
        #expect(info.version == "1.8.0" && info.build == 141)
        for missing in [nil, makeTemporaryDirectory()] {
            let none = CLIEnvironment.appInfo(of: missing)
            #expect(none.version == "" && none.build == 0)
        }
    }
}
