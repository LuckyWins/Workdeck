import Foundation
import Testing
@testable import Workdeck

/// Reading the names out of an SSH configuration (other Macs spec §5), in a temporary home folder.
struct SSHConfigHostsTests {
    private let home = makeTemporaryDirectory()

    /// A file of `~/.ssh`, or of the home folder.
    @discardableResult
    private func write(_ text: String, to path: String = ".ssh/config") throws -> URL {
        let file = home.appending(path: path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
        return file
    }

    private func hosts() -> [String] { SSHConfigHosts.read(home.appending(path: ".ssh/config"), home: home) }

    @Test func hostsComeWithoutPatterns() throws {
        #expect(hosts().isEmpty)
        try write("""
        # Host commented
        User sam
        Host studio mini  # Host comment
          HostName 10.0.0.2
          HostKeyAlias alias
        Host * !studio 10.0.? gate.example.com *.local
        HOST=equals\r
          host = "quoted" 'single' mini\r
        \tHost\t"" tab
        Match host matched
          User lee
        Match originalhost mini exec "Host x"
        Hostname not-a-host
        Host last
        """)
        #expect(hosts() == ["studio", "mini", "gate.example.com", "equals", "quoted", "single", "tab", "last"])

        try write((1...60).map { "Host mac\($0)\n" }.joined())
        #expect(hosts() == (1...50).map { "mac\($0)" })
    }

    @Test func includesAreFollowed() throws {
        try write("""
        Include more.conf conf.d/*.conf
        Host first
        Host *
        include = "~/Library/With Space/ssh" ~/Library/With\\ Space/two
        Include \(home.path)/absolute none.conf
        Host last first
        """)
        try write("Host more", to: ".ssh/more.conf")
        try write("Host b", to: ".ssh/conf.d/b.conf")
        try write("Include nested\nHost a", to: ".ssh/conf.d/a.conf")
        try write("Host other", to: ".ssh/conf.d/other.txt")
        // Its place is `~/.ssh`, whichever file names it.
        try write("Host nested", to: ".ssh/nested")
        try write("Host spaced", to: "Library/With Space/ssh")
        try write("Host two", to: "Library/With Space/two")
        try write("Host absolute", to: "absolute")
        // What a pattern matches besides files: a folder, and a pipe that no one writes to.
        try FileManager.default.createDirectory(at: home.appending(path: ".ssh/conf.d/folder.conf"), withIntermediateDirectories: true)
        #expect(mkfifo(home.appending(path: ".ssh/conf.d/pipe.conf").path, 0o600) == 0)
        #expect(hosts() == ["more", "nested", "a", "b", "first", "spaced", "two", "absolute", "last"])
    }

    @Test func aLoopOfIncludesEnds() throws {
        try write("Host first\nInclude config *.conf\nInclude config\nHost last")
        try write("Include config *.conf\nHost a", to: ".ssh/a.conf")
        try write("Include *.conf config\nHost b", to: ".ssh/b.conf")
        #expect(hosts() == ["first", "b", "a", "last"])

        // As deep as `ssh` goes.
        try write("Include deep1\nHost h0")
        for depth in 1...20 { try write("Include deep\(depth + 1)\nHost h\(depth)", to: ".ssh/deep\(depth)") }
        #expect(hosts() == (0...16).reversed().map { "h\($0)" })
    }
}
