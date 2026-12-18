import Darwin
import Foundation
import Testing
@testable import Workdeck

/// Records the programs it is asked to run and answers with `status`.
private final class Runs: ProgramRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var calls: [[String]] = []
    let status: Int32?

    init(status: Int32? = 0) { self.status = status }

    var recorded: [[String]] { lock.withLock { calls } }

    func run(_ arguments: [String], environment: [String: String]) -> Int32? {
        lock.withLock { calls.append(arguments) }
        return status
    }
}

/// The separate instance that bootstraps the tmux server's job. Only made-up files in a temporary folder and a fake
/// runner: nothing here reaches launchd or Workdeck's own job.
@Suite(.serialized)
struct TmuxJobInstanceTests {
    private let label = "com.appcreators.workdeck.tmux"

    private func jobFile(in folder: URL, label: String? = nil, mode: mode_t = 0o600) throws -> URL {
        let job = TmuxServerJob(label: label ?? self.label, arguments: ["/opt/homebrew/bin/tmux", "-D"], environment: [:])
        let file = folder.appending(path: "tmux-server.plist")
        try job.propertyList().write(to: file)
        #expect(chmod(file.path, mode) == 0)
        return file
    }

    @Test func theInstanceIsOpenedAsANewHiddenAppAndWaitedFor() {
        let instance = TmuxJobInstance(bundle: URL(filePath: "/Applications/Workdeck.app"))
        #expect(instance.openArguments
            == ["/usr/bin/open", "-n", "-g", "-j", "-W", "/Applications/Workdeck.app", "--args", "--bootstrap-tmux-job"])
        #expect(TmuxJobInstance.argument == "--bootstrap-tmux-job")
    }

    /// Only the argument alone makes the instance; among others it ends the launch, which never goes on as the app.
    @Test func whatALaunchIs() {
        #expect(TmuxJobInstance.launch(["/A/Workdeck"]) == .app)
        #expect(TmuxJobInstance.launch(["/A/Workdeck", "-NSDocumentRevisionsDebugMode", "YES"]) == .app)
        #expect(TmuxJobInstance.launch(["/A/Workdeck", "--bootstrap-tmux-job"]) == .instance)
        #expect(TmuxJobInstance.launch(["/A/Workdeck", "--bootstrap-tmux-job", "extra"]) == .refused)
        #expect(TmuxJobInstance.launch(["/A/Workdeck", "-psn_0_1", "--bootstrap-tmux-job"]) == .refused)
    }

    /// The file Workdeck wrote is bootstrapped into the user's GUI domain, and `launchctl`'s status is the instance's.
    @Test func theJobsFileIsBootstrapped() throws {
        let folder = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try jobFile(in: folder)
        let runs = Runs(status: 0)
        #expect(TmuxJobInstance.bootstrap(file: file, label: label, runner: runs) == 0)
        #expect(runs.recorded == [["/bin/launchctl", "bootstrap", "gui/\(getuid())", file.path]])
        #expect(TmuxJobInstance.bootstrap(file: file, label: label, runner: Runs(status: 5)) == 5)
        #expect(TmuxJobInstance.bootstrap(file: file, label: label, runner: Runs(status: nil)) == 1)
    }

    /// Anything but the file Workdeck writes is refused, and nothing runs.
    @Test func anotherFileIsRefused() throws {
        let folder = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let runs = Runs()
        // Missing.
        #expect(TmuxJobInstance.bootstrap(file: folder.appending(path: "tmux-server.plist"), label: label, runner: runs) == 1)
        // Another label.
        let other = try jobFile(in: folder, label: "com.example.other")
        #expect(TmuxJobInstance.bootstrap(file: other, label: label, runner: runs) == 1)
        // Readable by others.
        let open = try jobFile(in: folder, mode: 0o644)
        #expect(TmuxJobInstance.bootstrap(file: open, label: label, runner: runs) == 1)
        // A link to a job's file.
        let real = folder.appending(path: "real.plist")
        try FileManager.default.moveItem(at: try jobFile(in: folder), to: real)
        let link = folder.appending(path: "tmux-server.plist")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        #expect(TmuxJobInstance.bootstrap(file: link, label: label, runner: runs) == 1)
        // Not a property list.
        try FileManager.default.removeItem(at: link)
        try Data("not a job".utf8).write(to: link)
        #expect(chmod(link.path, 0o600) == 0)
        #expect(TmuxJobInstance.bootstrap(file: link, label: label, runner: runs) == 1)
        #expect(runs.recorded.isEmpty)
    }

    /// The instance is opened only from the executable the app was launched from: once it is replaced on disk (an
    /// update waiting for the restart), there is none.
    @Test func anExecutableReplacedOnDiskHasNoInstance() throws {
        let folder = makeTemporaryDirectory()
        defer {
            try? FileManager.default.removeItem(at: folder)
            TmuxJobInstance.noteLaunch()
        }
        let app = folder.appending(path: "Made Up.app")
        let macOS = app.appending(path: "Contents/MacOS")
        try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
        let info: [String: Any] = ["CFBundleExecutable": "MadeUp", "CFBundleIdentifier": "com.example.madeup",
                                   "CFBundlePackageType": "APPL"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: app.appending(path: "Contents/Info.plist"))
        let executable = macOS.appending(path: "MadeUp")
        try Data("one".utf8).write(to: executable)
        let bundle = try #require(Bundle(url: app))
        let found = try #require(bundle.executableURL)
        #expect(found.resolvingSymlinksInPath().path == executable.resolvingSymlinksInPath().path)

        TmuxJobInstance.noteLaunch(executable: nil)
        #expect(TmuxJobInstance.current(bundle: bundle) == nil)
        TmuxJobInstance.noteLaunch(executable: executable)
        #expect(TmuxJobInstance.current(bundle: bundle)?.bundle.lastPathComponent == "Made Up.app")
        // Replaced as an install replaces it: another file at the same path.
        let replacement = macOS.appending(path: ".MadeUp.new")
        try Data("two".utf8).write(to: replacement)
        #expect(rename(replacement.path, executable.path) == 0)
        #expect(TmuxJobInstance.current(bundle: bundle) == nil)
        // Copied over in place: the same file, another size.
        TmuxJobInstance.noteLaunch(executable: executable)
        #expect(TmuxJobInstance.current(bundle: bundle) != nil)
        try Data("three!".utf8).write(to: executable, options: [])
        #expect(TmuxJobInstance.current(bundle: bundle) == nil)
        // A debug build's code beside a stub that stays: its dylib is part of the build.
        TmuxJobInstance.noteLaunch(executable: executable)
        let dylib = URL(filePath: executable.path + ".debug.dylib")
        try Data("code".utf8).write(to: dylib)
        #expect(TmuxJobInstance.current(bundle: bundle) == nil)
        TmuxJobInstance.noteLaunch(executable: executable)
        #expect(TmuxJobInstance.build(of: executable)?.count == 2)
        #expect(TmuxJobInstance.current(bundle: bundle) != nil)
        try FileManager.default.removeItem(at: dylib)
        try Data("new code".utf8).write(to: dylib)
        #expect(TmuxJobInstance.current(bundle: bundle) == nil)
    }
}
