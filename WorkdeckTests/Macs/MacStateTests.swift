import Foundation
import Testing
@testable import Workdeck

extension MacChat {
    static func made(_ id: String = "chat-1", _ status: SessionStatus = .working, title: String? = nil, tmuxSession: String? = nil) -> MacChat {
        MacChat(ClaudeSession(id: id, cwd: "/Users/sam/work/api-server", status: status, since: fixedNow, lastEventAt: fixedNow),
                title: title, tmuxSession: tmuxSession)
    }

    /// One without its first prompt: after a start, a `/clear`, a resume.
    static func blank(_ id: String, tmuxSession: String? = nil) -> MacChat {
        var session = ClaudeSession(id: id, cwd: "/Users/sam/work/api-server", status: .idle, since: fixedNow, lastEventAt: fixedNow)
        session.isBlank = true
        return MacChat(session, title: nil, tmuxSession: tmuxSession)
    }
}

extension MacState {
    static func made(_ chats: [MacChat]) -> MacState { MacState(chats: chats, hasTmux: true, hasClaudeHooks: true, hasCodexHooks: false) }
}

/// Another Mac's chats as they come over the link (other Macs spec §4).
struct MacStateTests {
    /// Dates with every bit in use.
    private func date(_ offset: Double) -> Date { fixedNow.addingTimeInterval(offset + 1 / 3) }

    private func session(_ status: SessionStatus = .working) -> ClaudeSession {
        var session = ClaudeSession(id: "chat-1", cwd: "/Users/sam/work/api-server/.claude/worktrees/fix-login", status: status, since: date(-60), lastEventAt: date(-1))
        session.pid = 4242
        session.pidSince = date(-900)
        session.entrypoint = "claude-vscode"
        session.hostBundleID = "com.example.editor"
        session.termProgram = "vscode"
        session.instance = "work"
        session.action = "Edit Login.swift"
        session.steps = [
            SessionStep(toolUseID: "t1", action: "Run the tests", at: date(-30), tool: "Bash"),
            SessionStep(toolUseID: "t2", action: "Edit Login.swift", lines: LineCounts(added: 12, removed: 3), at: date(-20), tool: "Edit"),
        ]
        session.turn = TurnEdits(startedAt: date(-800), edits: 3, added: 40, removed: 7, files: ["Login.swift", "Session.swift"])
        session.workStartedAt = date(-800)
        session.quietSince = date(-810)
        session.agents = ["a1", "a2", "a3"].map {
            RunningAgent(id: $0, type: "Explore", description: "Find the callers", startedAt: date(-40), action: "Read Login.swift", lastSeenAt: date(-5),
                         model: "opus", modelID: "claude-opus-5-5", isBackground: true, steps: 4, transcriptPath: "/Users/sam/agents/a1.jsonl",
                         actionToolUseID: "t9", actionLines: LineCounts(added: 1, removed: 2))
        }
        return session
    }

    private func overTheLine(_ state: MacState) throws -> MacState {
        guard case .state(let read)? = LinkMessage(line: LinkMessage.state(state).line) else { throw CocoaError(.coderReadCorrupt) }
        return read
    }

    private func overTheLine(_ session: ClaudeSession, title: String? = nil) throws -> ClaudeSession {
        let read = try overTheLine(.made([MacChat(session, title: title, tmuxSession: "chat-1-2")]))
        return try #require(read.chats.first?.chat(on: .mini))
    }

    @Test func aChatSurvivesTheLine() throws {
        let id = "\(MacID.mini.text)/chat-1"
        for status in [SessionStatus.working, .waiting, .idle, .compacting] {
            let here = session(status)
            let state = MacState.made([MacChat(here, title: "Fix the login", tmuxSession: "chat-1-2")])
            #expect(try overTheLine(state) == state)
            let read = try overTheLine(here)
            #expect(read.id == id)
            var row = SessionsPresentation.viewState(sessions: [here], now: fixedNow, showsAccounts: true).rows
            row[0].id = id
            #expect(SessionsPresentation.viewState(sessions: [read], now: fixedNow, showsAccounts: true).rows == row)
            #expect([read.since, read.lastEventAt, read.workStartedAt, read.quietSince] == [here.since, here.lastEventAt, here.workStartedAt, here.quietSince])
        }
        #expect(try overTheLine(session()).cwd == "/api-server")

        // Work that ends, and work that waits, tell the same as there.
        var before = session(), done = session(.idle), waits = session(.waiting)
        before.agents = []
        (done.agents, done.since, done.lastStopAt) = ([], date(0), date(0))
        waits.waitingAgentID = "a1"
        for after in [done, waits] {
            func outcome(_ sessions: [ClaudeSession]) -> SessionAlertPolicy.Outcome {
                SessionAlertPolicy.evaluate(previous: [sessions[0]], current: [sessions[1]], notifyFinished: true, finishedAfter: 600,
                                            notifyNeedsYou: true, frontmostBundleID: nil)
            }
            let here = outcome([before, after]), there = try outcome([overTheLine(before), overTheLine(after)])
            #expect(here.notes == there.notes && here.alerts.count == 1)
            let expected: LimitsAlert = after.status == .idle
                ? .sessionFinished(project: "api-server", worked: date(0).timeIntervalSince(date(-800)), sessionID: id)
                : .sessionNeedsYou(project: "api-server", sessionID: id)
            #expect(there.alerts == [expected])
        }
    }

    /// One whose folder is not known, or is the disk itself.
    @Test func aProjectIsCalledAsThere() throws {
        for cwd in [nil, "/", "/work/My App", "/work/50%25 off"] {
            var here = session()
            here.cwd = cwd
            #expect(try overTheLine(here).projectName == here.projectName)
        }
    }

    /// Its pane there needs it to be known. What it did before a resume, say, the notch there does not show.
    @Test func aBlankChatGoesOverBare() throws {
        var here = session(.waiting)
        (here.isBlank, here.waitingAgentID) = (true, "a1")
        let read = try #require(try overTheLine(.made([MacChat(here, title: "Fix the login", tmuxSession: "chat-1")])).chats.first)
        #expect(read.isBlank && read.tmuxSession == "chat-1" && read.project == here.projectName && read.instance == "work")
        #expect(read.title == nil && read.status == .idle && read.action == nil && read.waitingAgentID == nil)
        #expect(read.steps.isEmpty && read.agents.isEmpty && read.turn.edits == 0 && read.turn.files == 0)
        #expect(read.workStartedAt == nil && read.quietSince == nil && read.lastStopAt == nil && read.statusBeforeCompact == nil)
    }

    @Test func noPathOrProcessGoesOver() {
        let line = String(decoding: LinkMessage.state(.made([MacChat(session(), title: "Fix the login", tmuxSession: "chat-1")])).line, as: UTF8.self)
        #expect(line.contains("api-server") && line.contains("Fix the login"))
        for text in ["Users", "sam", "worktrees", "fix-login", "4242", "com.example.editor", "vscode", "jsonl", "Session.swift"] {
            #expect(!line.contains(text), "\(text)")
        }
    }

    // MARK: A stranger's

    /// A line as a stranger would write it: one good chat, then the same one with some values changed.
    private func read(_ changes: [String: Any]) throws -> [MacChat] {
        let good = LinkMessage.state(.made([MacChat(session(), title: "Fix the login", tmuxSession: "chat-1")])).line
        var message = try #require(JSONSerialization.jsonObject(with: good) as? [String: Any])
        var state = try #require(message["state"] as? [String: Any])
        let chat = try #require((state["chats"] as? [[String: Any]])?.first)
        state["chats"] = [chat.merging(["session": "good"]) { $1 }, chat.merging(changes) { $1 }]
        message["state"] = state
        guard case .state(let read)? = try LinkMessage(line: JSONSerialization.data(withJSONObject: message)) else { throw CocoaError(.coderReadCorrupt) }
        #expect(read.chats.first?.session == "good")
        return Array(read.chats.dropFirst())
    }

    @Test func aStrangersStateIsBounded() throws {
        #expect(try read([:]).count == 1)
        // More than Workdeck itself would send.
        var many = MacState.made([])
        many.chats = (0..<201).map { .made("chat-\($0)") }
        #expect(try overTheLine(many).chats.count == 200)
        many.chats = [.made("one"), .made("one"), .made("two")]
        #expect(try overTheLine(many).chats.map(\.session) == ["one", "two"])

        #expect(try read(["title": String(repeating: "a", count: 10_000)]).first?.title?.count == 200)
        #expect(try read(["title": "Fix\u{1b}[31m\nit\u{202e}"]).first?.title == "Fix[31mit")
        #expect(try read(["title": "\n \u{7}"]).first?.title == nil)
        #expect(try read(["action": String(repeating: "a\n", count: 10_000)]).first?.action == String(repeating: "a", count: 100))
        #expect(try read(["project": "../a/.claude/worktrees/b"]).first?.chat(on: .mini)?.cwd == "/..a.claudeworktreesb")

        for (key, value) in [("session", "../chat"), ("session", String(repeating: "a", count: 65)), ("tmuxSession", "a:0"), ("tmuxSession", "-t"),
                             ("waitingAgentID", "a/b"), ("status", "dancing"), ("agent", "other"), ("since", "today")] {
            #expect(try read([key: value]).isEmpty, "\(key) \(value)")
        }
        // As a number of seconds none of these fits a whole number.
        for key in ["since", "lastEventAt", "workStartedAt", "quietSince", "lastStopAt"] {
            for value in [1e300, -1e300] { #expect(try read([key: value]).isEmpty, "\(key)") }
        }
        let huge = 1e300, lines = ["added": -5, "removed": Int.max]
        #expect(try read(["turn": ["startedAt": huge, "edits": 1, "lines": lines, "files": 1]]).isEmpty)
        #expect(try read(["steps": [["action": "Read", "at": huge]]]).isEmpty)
        let agent: [String: Any] = ["id": "a1", "kind": "Explore", "startedAt": 0, "isBackground": false, "steps": -1]
        #expect(try read(["agents": [agent.merging(["startedAt": huge]) { $1 }]]).isEmpty)
        #expect(try read(["agents": [agent.merging(["id": "a/b"]) { $1 }]]).isEmpty)

        let counted = try #require(read(["turn": ["startedAt": 0, "edits": Int.max, "lines": lines, "files": Int.max],
                                         "agents": Array(repeating: agent, count: 500)]).first)
        #expect(counted.turn == .init(startedAt: Date(timeIntervalSinceReferenceDate: 0), edits: LineCounts.maxCount,
                                      lines: .init(added: 0, removed: LineCounts.maxCount), files: 100))
        #expect(counted.agents.count == 100 && counted.agents[0].steps == 0)
    }

    /// Not even a number for this Mac: JSON can write it all the same.
    @Test func aDateThatIsNotFiniteLosesItsChatOnly() throws {
        let line = String(decoding: LinkMessage.state(.made([.made("one"), .made("two")])).line, as: UTF8.self)
        let since = "\"since\":\(fixedNow.timeIntervalSinceReferenceDate.formatted(.number.grouping(.never)))"
        let range = try #require(line.range(of: since))
        guard case .state(let read)? = LinkMessage(line: Data(line.replacingCharacters(in: range, with: "\"since\":1e999").utf8)) else {
            Issue.record("The whole state was lost")
            return
        }
        #expect(read.chats.count == 1)
    }

    /// The chat stays, as one outside tmux: the other Mac takes no such name, and nothing could attach by it.
    @Test func aSessionTheUserRenamedIsNoName() throws {
        for name in ["my chat", "-t", "a:0", "a.b"] { #expect(MacChat.made("chat-1", tmuxSession: name).tmuxSession == nil, "\(name)") }
        #expect(try overTheLine(.made([.made("chat-1", tmuxSession: "my chat")])).chats.map(\.session) == ["chat-1"])
        #expect(MacChat.made("chat-1", tmuxSession: "chat-1-2").tmuxSession == "chat-1-2")
    }

    @Test func oneIDOnTwoMacsIsTwoChats() throws {
        let chat = MacChat.made("chat-1", tmuxSession: "chat-1")
        let ids = [MacID.mini, .studio].compactMap { chat.chat(on: $0)?.id }
        #expect(Set(ids + [chat.session]).count == 3)
    }

    @Test func itsDescriptionNamesNothing() {
        let chat = MacChat(session(), title: "Fix the login", tmuxSession: "chat-1")
        for (value, type) in [(chat as any CustomReflectable, "chat"), (MacState.made([chat]), "state"), (LinkMessage.state(.made([chat])), "state")] {
            #expect("\(value)" == type && String(reflecting: value) == type)
            var dumped = ""
            dump(value, to: &dumped)
            for text in ["login", "api-server", "chat-1", "Login.swift"] { #expect(!dumped.contains(text), "\(dumped)") }
        }
        for part in [chat.steps[0], chat.turn, chat.agents[0]] as [Any] {
            var text = "\(part) \(String(reflecting: part))"
            dump(part, to: &text)
            for word in ["Run", "Bash", "t1", "40", "Explore", "callers", "a1", "opus"] { #expect(!text.contains(word), "\(text)") }
        }
    }
}
