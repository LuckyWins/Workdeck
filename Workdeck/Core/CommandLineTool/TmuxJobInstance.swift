import Darwin
import Foundation
import OSLog
import Synchronization

/// A separate instance of Workdeck that bootstraps the tmux server's launchd job and ends at once (`WorkdeckMain`),
/// started through LaunchServices so the job is not counted as the app's.
///
/// launchd counts a job as the app whose process asked for it, and a job such a job starts as that app's too. When an
/// app quits or crashes while it is in front, loginwindow removes the jobs counted as the app's (`removing job: caller =
/// loginwindow`, then SIGTERM): on 2026-12-18 that ended Workdeck's tmux server and every chat in it when an install quit
/// Workdeck with Control Room in front. An app LaunchServices starts is counted as itself; the instance is an agent
/// (`LSUIElement`) that never comes to the front and ends as soon as launchd has the job, so loginwindow never removes
/// the jobs counted as its own. Verified with a test app and a test label on macOS 27.0.1: launchd listed the job under
/// the instance's coalition and none under the app's, and the job ran on after both ended.
nonisolated struct TmuxJobInstance: Equatable, Sendable {
    /// The argument that makes Workdeck the instance; nothing else is read from the arguments.
    static let argument = "--bootstrap-tmux-job"

    /// The app bundle the instance is opened from.
    let bundle: URL

    /// `open` the instance as a new one (`-n`), not brought to the front (`-g`), hidden (`-j`), and wait until it ends
    /// (`-W`).
    var openArguments: [String] {
        ["/usr/bin/open", "-n", "-g", "-j", "-W", bundle.path, "--args", Self.argument]
    }

    /// What a launch with `arguments` (the process's, the executable's path first) is: the app; the instance, opened
    /// with `argument` alone; or neither, `argument` among others, which ends at once: a launch that names the
    /// instance never goes on as the app.
    enum Launch: Equatable, Sendable {
        case app, instance, refused
    }

    static func launch(_ arguments: [String]) -> Launch {
        guard arguments.dropFirst().contains(argument) else { return .app }
        return arguments.count == 2 ? .instance : .refused
    }

    /// This app's bundle, when the build on disk is still the one running: a bundle replaced since (an update or an
    /// install waiting for the restart) may be an older build that does not know `argument` and would run as a second
    /// Workdeck. `nil` too when the app does not run from a bundle or its launch was not noted.
    static func current(bundle: Bundle = .main) -> TmuxJobInstance? {
        guard bundle.bundleURL.pathExtension == "app", let executable = bundle.executableURL,
              let launched = launchedBuild.withLock({ $0 }), launched == build(of: executable) else {
            return nil
        }
        return TmuxJobInstance(bundle: bundle.bundleURL)
    }

    /// The running build's files, noted as the app starts (`WorkdeckMain`), before anything can replace them.
    static func noteLaunch(executable: URL? = Bundle.main.executableURL) {
        let build = executable.flatMap(build(of:))
        launchedBuild.withLock { $0 = build }
    }

    private static let launchedBuild = Mutex<[FileIdentity]?>(nil)

    /// The build's files: the executable, and the `<executable>.debug.dylib` beside it that holds the code of an Xcode
    /// debug build (whose executable is a stub that may not change between builds). `nil` without the executable.
    static func build(of executable: URL) -> [FileIdentity]? {
        guard let main = FileIdentity(executable.path) else { return nil }
        return [main] + [FileIdentity(executable.path + ".debug.dylib")].compactMap { $0 }
    }

    /// A file as the file system knows it: a file replaced at the same path has another inode, and one rewritten in
    /// place (a copy over it) another size or time.
    struct FileIdentity: Equatable, Sendable {
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let seconds: Int
        let nanoseconds: Int

        init?(_ path: String) {
            var info = stat()
            guard stat(path, &info) == 0 else { return nil }
            device = info.st_dev
            inode = info.st_ino
            size = info.st_size
            seconds = info.st_mtimespec.tv_sec
            nanoseconds = info.st_mtimespec.tv_nsec
        }
    }

    // MARK: The instance

    /// What the instance does: bootstraps the job Workdeck wrote to its support folder, then ends with `launchctl`'s
    /// status (1 when it did not run).
    static func runAsInstance() -> Int32 {
        let file = WorkdeckPaths.standard().supportDirectory.appending(path: TmuxServerStarter.jobFileName)
        let status = bootstrap(file: file, label: TmuxServerStarter.standardLabel, runner: SystemProgramRunner())
        WorkdeckLog.cli.notice("tmux server: the separate instance's bootstrap ended with status \(status, privacy: .public)")
        return status
    }

    /// Bootstraps the job in `file` into the user's GUI domain when it is the file Workdeck writes: a regular file, not a
    /// link, of this user's, readable by no one else (mode 0600), whose label is `label`. Nothing else is bootstrapped:
    /// the file and the label are the instance's own, never from its arguments. `launchctl`'s status, or 1.
    static func bootstrap(file: URL, label: String, userID: uid_t = getuid(), runner: ProgramRunning) -> Int32 {
        var info = stat()
        guard lstat(file.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == userID,
              info.st_mode & 0o077 == 0, let data = FileManager.default.contents(atPath: file.path),
              let job = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              job["Label"] as? String == label else { return 1 }
        return runner.run(["/bin/launchctl", "bootstrap", "gui/\(userID)", file.path],
                          environment: ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]) ?? 1
    }
}
