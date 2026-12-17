import Foundation
import Testing
@testable import Workdeck

struct ClaudeInstanceTests {
    let home = URL(filePath: "/Users/test")

    @Test func mainAndExtraPaths() {
        let main = ClaudeInstance.main(home: home)
        #expect(main.isMain)
        #expect(main.command == "claude")
        #expect(main.directory.path == "/Users/test/.claude")
        #expect(main.accountFile.path == "/Users/test/.claude.json")
        #expect(main.displayPath(home: home) == "~/.claude")
        let work = ClaudeInstance.extra(named: "work", home: home)
        #expect(!work.isMain)
        #expect(work.command == "claude-work")
        #expect(work.projectsDirectory.path == "/Users/test/.claude-work/projects")
        #expect(work.accountFile.path == "/Users/test/.claude-work/.claude.json")
        #expect(work.displayPath(home: home) == "~/.claude-work")
    }

    @Test func names() {
        #expect(InstanceNameError.check("work", existing: []) == nil)
        #expect(InstanceNameError.check("team-2", existing: []) == nil)
        #expect(InstanceNameError.check("", existing: []) == .empty)
        #expect(InstanceNameError.check(String(repeating: "a", count: 21), existing: []) == .tooLong)
        #expect(InstanceNameError.check("Work", existing: []) == .invalidCharacters)
        #expect(InstanceNameError.check("wörk", existing: []) == .invalidCharacters)
        #expect(InstanceNameError.check("a b", existing: []) == .invalidCharacters)
        #expect(InstanceNameError.check("-work", existing: []) == .invalidCharacters)
        #expect(InstanceNameError.check("main", existing: []) == .reserved)
        #expect(InstanceNameError.check("work", existing: ["work"]) == .taken)
    }
}

@MainActor
struct ClaudeInstanceStoreTests {
    let defaults = makeTestDefaults()
    let home = URL(filePath: "/Users/test")

    @Test func mainIsAlwaysFirst() {
        #expect(ClaudeInstanceStore(defaults: defaults, home: home).instances.map(\.name) == ["main"])
    }

    @Test func addPersistsAndRemoveForgets() throws {
        let store = ClaudeInstanceStore(defaults: defaults, home: home)
        let work = try store.add("work")
        #expect(work.directory.path == "/Users/test/.claude-work")
        #expect(ClaudeInstanceStore(defaults: defaults, home: home).instances.map(\.name) == ["main", "work"])
        #expect(store.validate("work") == .taken)
        #expect(throws: InstanceNameError.taken) { try store.add("work") }
        store.remove("work")
        #expect(store.instances.map(\.name) == ["main"])
    }

    @Test func ignoresInvalidStoredNames() {
        defaults.set(["work", "../evil", "main"], forKey: ClaudeInstanceStore.key)
        #expect(ClaudeInstanceStore(defaults: defaults, home: home).instances.map(\.name) == ["main", "work"])
    }

    private func makeStore(_ names: [String]) -> ClaudeInstanceStore {
        defaults.set(names, forKey: ClaudeInstanceStore.key)
        return ClaudeInstanceStore(defaults: defaults, home: home)
    }

    @Test func anAccountTurnedOffLeavesTheEnabledList() throws {
        let store = makeStore(["work", "personal"])
        try store.setOn("personal", false)
        #expect(store.enabledInstances.map(\.name) == ["main", "work"])
        #expect(!store.isOn("personal"))
        try store.setOn("personal", true)
        #expect(store.enabledInstances.map(\.name) == ["main", "work", "personal"])
    }

    @Test func theLastAccountOnCannotBeTurnedOff() throws {
        let store = makeStore(["work", "personal"])
        try store.setOn("main", false)
        try store.setOn("work", false)
        #expect(throws: AccountPowerError.lastOn) { try store.setOn("personal", false) }
        #expect(store.isOn("personal"))
        #expect(AccountPowerError.lastOn.message == InstanceText.lastOnHelp)
    }

    @Test func mainCanBeOff() throws {
        let store = makeStore(["work"])
        try store.setOn("main", false)
        #expect(store.enabledInstances.first?.name == "work")
    }

    @Test func anUnknownNameIsRefused() {
        let store = makeStore(["work"])
        #expect(throws: AccountPowerError.unknown) { try store.setOn("nobody", false) }
    }

    @Test func aHandEditedSetThatTurnsAllOffKeepsMainOn() {
        defaults.set(["main", "work", "ghost"], forKey: ClaudeInstanceStore.offKey)
        let store = makeStore(["work"])
        #expect(store.isOn("main"))
        #expect(!store.isOn("work"))
        #expect(store.enabledInstances.map(\.name) == ["main"])
    }

    @Test func removeAndAddForgetTheOffState() throws {
        let store = makeStore(["personal"])
        try store.setOn("personal", false)
        store.remove("personal")
        _ = try store.add("personal")
        #expect(store.isOn("personal"))
    }

    @Test func theStoredSetIsTheEffectiveOne() throws {
        let store = makeStore(["work", "personal"])
        try store.setOn("main", false)
        try store.setOn("work", false)
        store.remove("personal")
        #expect(store.isOn("main"))
        _ = try store.add("x")
        #expect(store.isOn("main"))
        #expect(!store.isOn("work"))
    }

    @Test func theTextsAreExact() {
        #expect(InstanceText.turnedOff("work") == "work is turned off. Turn it on in Workdeck's Settings or workdeck /settings.")
        #expect(InstanceText.noAccountNamed("work") == "No account named work.")
        #expect(AccountPowerError.unknown.message == InstanceText.noSuchAccount)
    }
}
