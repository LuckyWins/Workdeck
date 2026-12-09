import Foundation
import Testing
@testable import Workdeck

struct CommandLineToolTests {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "CommandLineToolTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func link() throws -> CommandLineToolLink {
        let home = try folder()
        return .standard(home: home, bundle: Bundle(path: "/Applications/Workdeck.app") ?? .main)
    }

    @Test func missingLinkIsMissing() throws {
        #expect(try link().status() == .missing)
    }

    @Test func installCreatesFolderAndLink() throws {
        let l = try link()
        try l.install()
        #expect(l.status() == .installed)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: l.linkURL.path) == l.toolURL.path)
    }

    @Test func linkIntoAnotherCopyIsOtherCopyAndInstallFixesIt() throws {
        let l = try link()
        let other = "/Volumes/X/Workdeck.app/Contents/Helpers/workdeck"
        try FileManager.default.createDirectory(at: l.linkURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: l.linkURL.path, withDestinationPath: other)
        #expect(l.status() == .otherCopy(other))
        try l.install()
        #expect(l.status() == .installed)
    }

    @Test func foreignFileIsNeverReplaced() throws {
        let l = try link()
        try FileManager.default.createDirectory(at: l.linkURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: l.linkURL)
        #expect(l.status() == .foreignFile)
        #expect(throws: CommandLineToolLinkError.self) { try l.install() }
        #expect(try Data(contentsOf: l.linkURL) == Data("mine".utf8))
    }

    @Test func linkErrorHasARealDescription() {
        let error: Error = CommandLineToolLinkError(message: "left as it is")
        #expect(error.localizedDescription == "left as it is")
    }

    @Test func linkIntoAnotherCopyFromATranslocatedAppIsTranslocated() throws {
        let home = try folder()
        let l = CommandLineToolLink(
            linkURL: home.appending(path: ".local/bin/workdeck"),
            toolURL: URL(filePath: "/private/var/folders/x/AppTranslocation/ABC/d/Workdeck.app/Contents/Helpers/workdeck")
        )
        try FileManager.default.createDirectory(at: l.linkURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: l.linkURL.path, withDestinationPath: "/Applications/Workdeck.app/Contents/Helpers/workdeck")
        #expect(l.status() == .translocated)
        #expect(throws: CommandLineToolLinkError.self) { try l.install() }
    }

    @Test func linkElsewhereIsForeign() throws {
        let l = try link()
        try FileManager.default.createDirectory(at: l.linkURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: l.linkURL.path, withDestinationPath: "/usr/bin/true")
        #expect(l.status() == .foreignFile)
    }

    @MainActor private func hint(path: String, folder: URL) async throws -> Bool {
        let output = Data("noise\nWORKDECK_PATH=\(path)\nmore\n".utf8)
        let runner = FakeProcessRunner(ProcessResult(exitCode: 0, stdout: output, timedOut: false))
        let l = CommandLineToolLink(linkURL: folder.appending(path: "workdeck"), toolURL: folder.appending(path: "tool"))
        let controller = CommandLineToolController(link: l, runner: runner)
        await controller.refresh()
        return controller.pathHint
    }

    @MainActor @Test func pathHintWhenLoginPathLacksTheFolder() async throws {
        let bin = try folder()
        #expect(try await hint(path: "/usr/bin:/bin", folder: bin) == true)
        #expect(try await hint(path: "/usr/bin:\(bin.path)", folder: bin) == false)
    }

    @MainActor @Test func theLastMarkerLineDecides() async throws {
        let bin = try folder()
        let output = Data("WORKDECK_PATH=\(bin.path)\nWORKDECK_PATH=/usr/bin\n".utf8)
        let runner = FakeProcessRunner(ProcessResult(exitCode: 0, stdout: output, timedOut: false))
        let l = CommandLineToolLink(linkURL: bin.appending(path: "workdeck"), toolURL: bin.appending(path: "tool"))
        let controller = CommandLineToolController(link: l, runner: runner)
        await controller.refresh()
        #expect(controller.pathHint == true)
    }

    @Test func translocatedAppIsNotOfferedAnInstall() throws {
        let home = try folder()
        let l = CommandLineToolLink(
            linkURL: home.appending(path: ".local/bin/workdeck"),
            toolURL: URL(filePath: "/private/var/folders/x/AppTranslocation/ABC/d/Workdeck.app/Contents/Helpers/workdeck")
        )
        #expect(l.status() == .translocated)
        #expect(throws: CommandLineToolLinkError.self) { try l.install() }
        #expect(!FileManager.default.fileExists(atPath: l.linkURL.deletingLastPathComponent().path))
    }

    @MainActor @Test func noAnswerMeansNoHint() async throws {
        let runner = FakeProcessRunner(ProcessResult(exitCode: -1, stdout: Data(), timedOut: true))
        let bin = try folder()
        let l = CommandLineToolLink(linkURL: bin.appending(path: "workdeck"), toolURL: bin.appending(path: "tool"))
        let controller = CommandLineToolController(link: l, runner: runner)
        await controller.refresh()
        #expect(controller.pathHint == false)
    }
}
