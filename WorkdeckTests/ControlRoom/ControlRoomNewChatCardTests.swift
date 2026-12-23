import AppKit
import Carbon.HIToolbox
import SwiftUI
import Testing
import Vision
@testable import Workdeck

/// The New chat card (dialogs spec §4, artboard 0C) in Control Room's window: what it shows, its keys, its four ways in,
/// and the start, on made-up folders, git and tmux. What it picks and starts is `NewChatModelTests`'. One test at a time,
/// as in `ControlRoomDialogCardTests`: a field has the keyboard only in a window that is key.
@MainActor
@Suite(.serialized)
struct ControlRoomNewChatCardTests {
    private typealias Views = ControlRoomGridViewsTests
    private let defaults = makeTestDefaults()
    let chat = NewChatFixture()
    private let room = ControlRoomFixture()
    private let folders = Folders()
    private let panes = Panes()

    /// What "Choose a folder…" is answered with, and how often it was asked.
    @MainActor private final class Folders {
        var answer: URL?
        var asked = 0
    }

    /// How often the card asked where its chat goes: each time it is drawn.
    @MainActor private final class Panes {
        var asked = 0
    }

    // MARK: What it shows

    @Test func theCardShowsTheArtboardsFieldsInOrder() async throws {
        try await showWindow { window, _, grid in
            let model = try await open(grid, in: window)
            model.place = .worktree
            await Views.expectSoon("no branch row") { Self.branchField(in: window) != nil }
            await ControlRoomHosting.poll(timeout: .milliseconds(100)) { false }
            let lines = try Self.lines(inTheCardOf: window)
            // Top to bottom, as the artboard has them; the Mac's row, the branch's sentence and the footer as the spec.
            var last: CGFloat = -1
            for text in [
                "New chat", "PROJECT", "Find a project", "Workdeck", "api-server", "landing", "Choose a folder", "MAC", "AGENT",
                "Claude Code", "2.1.35", "WORKS IN", "Project folder", "on main, the files as they are", "BRANCH", "New branch",
                "Starts from main's last commit. Uncommitted changes stay in the project folder.", "FIRST MESSAGE", "What should it do? (optional)",
                "Opens in pane 3.",
            ] {
                let line = try #require(lines.first { $0.shows(text) && $0.frame.minY > last - 2 }, "no \(text) after \(last): \(lines.map(\.text))")
                last = line.frame.minY
            }
            // Side by side: the agents, then the accounts with their limits, as wide as the artboard's 1 : 2.
            for text in ["Worktree", "on another branch, with files of its own", "ACCOUNT", "main", "work", "dev", "62% · resets 1 h 20", "12% · most left", "91% · resets 25 min", "Codex", "0.98.0",
                         "new-chat", "from"] {
                #expect(lines.contains { $0.shows(text) }, "no \(text): \(lines.map(\.text))")
            }
            for text in ["Cancel", "Start chat"] {
                let button = try #require(lines.first { $0.shows(text) })
                #expect(abs(button.frame.midY - last) < 20, "\(text) is not beside the footer")
            }
            let agent = try #require(Self.stop("Codex", in: window)).frameInContent
            let account = try #require(Self.stop("main", in: window)).frameInContent
            #expect(abs(agent.minY - account.minY) < 1 && abs(account.minX - agent.maxX - 16) < 1)
        }
    }

    /// The spec's place: 700 pt wide, 60 pt under the area's top.
    @Test func theCardIsWhereTheSpecPutsIt() async throws {
        try await showWindow { window, _, grid in
            try await open(grid, in: window)
            let frame = try #require(Views.shownCardFrame(in: window))
            let area = try #require(Views.detailFrame(in: window))
            #expect(abs(frame.width - 700) < 1 && abs(frame.midX - area.midX) < 1 && abs(frame.minY - area.minY - 60) < 1)
        }
    }

    @Test func theMacRowHasThisMacAndAddAMac() async throws {
        try await showWindow { window, _, grid in
            try await open(grid, in: window)
            let lines = try Self.lines(inTheCardOf: window)
            let mac = try #require(lines.first { $0.shows("Mac mini") })
            let others = try #require(lines.first { $0.shows("Other Macs") })
            #expect(abs(mac.frame.minY - others.frame.minY) < 3 && others.frame.minX > mac.frame.maxX)
            #expect(lines.contains { $0.shows("this Mac · 3 chats") } && lines.contains { $0.shows("Add a Mac…") })
            // There is nothing to choose yet, but the other opens its card.
            #expect(Self.stop("Mac mini", in: window) == nil && Self.stop("Other Macs", in: window)?.accessibilityRole() == .button)
        }
    }

    @Test func aFolderOutsideGitHasNoChoiceOfPlace() async throws {
        chat.git.states = [:]
        try await showWindow(inGit: false) { window, _, grid in
            let model = try await open(grid, in: window)
            await model.settle()
            await ControlRoomHosting.poll(timeout: .milliseconds(200)) { false }
            #expect(Self.stop("Project folder", in: window) == nil && Self.stop("Use a worktree", in: window) == nil)
            #expect(try !Self.lines(inTheCardOf: window).contains { $0.shows("WORKS IN") || $0.shows("BRANCH") })
        }
    }

    /// The chat works on the folder's branch: there is none to choose.
    @Test func theFolderHasNoBranchRow() async throws {
        chat.names = [chat.root.appending(path: "Workdeck").path: "Docs pass for the CLI"]
        try await showWindow { window, _, grid in
            try await open(grid, in: window)
            let (folder, worktree) = (try #require(Self.stop("Project folder, on main, the files as they are", in: window)),
                                      try #require(Self.stop("Worktree, on another branch, with files of its own", in: window)))
            #expect(folder.accessibilityValue() as? Int == 1 && worktree.accessibilityValue() as? Int == 0)
            #expect(folder.accessibilityRole() == .radioButton && folder.frameInContent.size == worktree.frameInContent.size)
            #expect(Self.branchField(in: window) == nil)
            let lines = try Self.lines(inTheCardOf: window)
            #expect(!lines.contains { $0.text == "BRANCH" }, "\(lines.map(\.text))")
            // The warning is under the two, its link after it on the same line.
            let warning = try #require(lines.first { $0.shows("Docs pass for the CLI works in this folder too: both would change the same files.") })
            let link = try #require(Self.stop("Use a worktree", in: window)).frameInContent
            #expect(warning.frame.minY > folder.frameInContent.maxY && abs(link.midY - warning.frame.midY) < 3 && link.minX > folder.frameInContent.maxX)
        }
    }

    /// The link picks the other card and goes with its warning. A click leaves the keyboard in the search; pressed by its
    /// key, it passes it on to the branch's name.
    @Test func useAWorktreePicksIt() async throws {
        for byKey in [false, true] {
            try await showWindow { window, _, grid in
                let model = try await open(grid, in: window)
                let link = try #require(Self.stop("Use a worktree", in: window))
                if byKey {
                    window.makeFirstResponder(link)
                    Self.type(" ", in: window)
                } else {
                    Views.click(at: link.frameInContent.center, in: window)
                }
                await Views.expectSoon("the link picked nothing") { model.place == .worktree }
                await Views.expectSoon { Self.stop("Use a worktree", in: window) == nil && Self.branchField(in: window) != nil }
                await ControlRoomHosting.poll(timeout: .milliseconds(200)) { false }
                #expect(Self.stop("Worktree", in: window)?.accessibilityValue() as? Int == 1)
                let field = byKey ? Self.branchField(in: window) : Self.search(in: window)
                #expect(field?.currentEditor() != nil && field?.currentEditor() === window.firstResponder, "\(String(describing: window.firstResponder))")
                #expect(try !Self.lines(inTheCardOf: window).contains { $0.shows("works in this folder too") })
            }
        }
    }

    /// A new branch: its name, where it starts, and what that means. One that exists has neither, and the keyboard its
    /// name had goes to the search.
    @Test func aWorktreeShowsItsBranch() async throws {
        chat.git.branchList = [GitBranch(name: "main"), GitBranch(name: "review-screen")]
        try await showWindow { window, _, grid in
            let model = try await open(grid, in: window)
            model.place = .worktree
            model.baseBranch = "review-screen"
            await model.settle()
            await Views.expectSoon { Self.branchField(in: window) != nil }
            let field = try #require(Self.branchField(in: window))
            window.makeFirstResponder(field)
            field.currentEditor()?.selectAll(nil)
            for key in "fix/x" { Self.type(key, in: window) }
            await Views.expectSoon { model.branchName == "fix/x" }
            var lines = await Self.lines(inTheCardOf: window, untilOneShows: "Starts from review-screen's last commit.")
            let base = try #require(Self.stop("Where the new branch starts, review-screen", in: window)).frameInContent
            #expect(base.minX > field.frameInContent.maxX && abs(base.midY - field.frameInContent.midY) < 6)
            #expect(lines.contains { $0.shows("Starts from review-screen's last commit.") } && !lines.contains { $0.shows("Uncommitted") })

            // A name that is taken: said in orange, and nothing starts.
            model.branchName = "review-screen"
            lines = await Self.lines(inTheCardOf: window, untilOneShows: "review-screen exists already. Pick it in the list to work on it.")
            #expect(lines.contains { $0.shows("review-screen exists already. Pick it in the list to work on it.") }, "\(lines.map(\.text))")
            Self.return(in: window)
            #expect(!model.isStarting && chat.starter.requests.isEmpty)

            // The chat did not start, its worktree stays.
            model.branchName = "fix/x"
            chat.starter.results = [.failure(.notStarted(worktree: chat.root.appending(path: "made")))]
            chat.starter.gate = { [chat] in chat.git.branchList?.append(GitBranch(name: "fix/x", worktree: chat.root.appending(path: "made"))) }
            Self.return(in: window)
            await Views.expectSoon { model.error != nil && Self.branchField(in: window) == nil }
            await Views.expectSoon("the search did not get the keyboard") { Self.searchHasKeyboard(in: window) }
            lines = await Self.lines(inTheCardOf: window, inPieces: true, untilOneShows: "This branch already has a worktree: the chat opens there.")
            #expect(lines.contains { $0.shows("This branch already has a worktree: the chat opens there.") }, "\(lines.map(\.text))")
            #expect(lines.contains { $0.shows("fix/x") } && !lines.contains { $0.shows("Starts from") })
        }
    }

    @Test func theRowsOfTheCardLeaveNamesOutOfDescriptions() {
        let repository = ControlRoomNewChatCard.Repository(
            current: "secret-current", place: .worktree, warning: "secret title works in this folder too", pick: .existing("secret-branch"),
            base: "secret-base", note: "secret title works in this worktree too", isNoteWarning: true
        )
        var dumped = ""
        dump(repository, to: &dumped)
        for text in ["\(repository)", String(reflecting: repository), dumped] { #expect(!text.contains("secret"), "\(text)") }
    }

    /// ↑↓ through the projects: the rows stay while git is asked, so the card does not jump, and nothing starts.
    @Test func thePlaceStaysWhileGitIsAsked() async throws {
        try await showWindow { window, _, grid in
            let model = try await open(grid, in: window)
            let frame = Views.shownCardFrame(in: window)
            let gate = TestGate()
            chat.git.stateGate = { _ in await gate.wait() }
            Self.arrow(.down, in: window)
            await ControlRoomHosting.poll(timeout: .milliseconds(200)) { false }
            #expect(!model.isCheckoutKnown && Self.stop("Project folder, on main", in: window) != nil)
            #expect(Self.stop("Use a worktree", in: window) != nil && Views.shownCardFrame(in: window) == frame)
            Self.commandReturn(in: window)
            #expect(!model.isStarting && chat.starter.requests.isEmpty)
            chat.git.states[chat.live[1].path] = nil
            gate.open()
            await Views.expectSoon("the choice stayed outside git") { Self.stop("Project folder", in: window) == nil }
        }
    }

    /// While git or the Default Account is still asked nothing starts, and the footer says why in place of its sentence:
    /// after a moment, or at once when Return or ⌘↩ is pressed. A press meanwhile is not kept: no chat starts by itself
    /// later.
    @Test func theFooterSaysTheProjectIsBeingRead() async throws {
        for waitsForGit in [true, false] {
            try await showWindow { window, _, grid in
                let model = try await open(grid, in: window)
                #expect(try Self.lines(inTheCardOf: window).contains { $0.shows("Opens in pane 3.") })
                let frame = Views.shownCardFrame(in: window)
                let (gate, pause) = (TestGate(), TestGate())
                if waitsForGit {
                    chat.git.stateGate = { _ in await gate.wait() }
                } else {
                    chat.defaultAccountGate = { _ in await gate.wait() }
                }
                chat.readingPause = { await pause.wait() }
                @MainActor func expectFooter(reading: Bool) async throws {
                    await ControlRoomHosting.poll(timeout: .milliseconds(200)) { false }
                    let lines = try Self.lines(inTheCardOf: window)
                    #expect(lines.contains { $0.shows("Reading the project") } == reading && lines.contains { $0.shows("Opens in pane 3.") } != reading,
                            "\(lines.map(\.text))")
                    #expect(Views.shownCardFrame(in: window) == frame)
                }
                Self.arrow(.down, in: window)
                #expect(!model.canStart)
                try await expectFooter(reading: false)
                if waitsForGit {
                    pause.open()
                } else {
                    Self.return(in: window)
                }
                try await expectFooter(reading: true)
                Self.return(in: window)
                Self.commandReturn(in: window)
                gate.open()
                await model.settle()
                try await expectFooter(reading: false)
                #expect(model.canStart && !model.isStarting && chat.starter.requests.isEmpty, "a press was kept")

                // ⌘↩ says it at once too.
                let next = TestGate()
                (chat.git.stateGate, chat.defaultAccountGate) = ({ _ in await next.wait() }, nil)
                chat.readingPause = { await endlessPause() }
                Self.arrow(.down, in: window)
                Self.commandReturn(in: window)
                try await expectFooter(reading: true)
                next.open()
                pause.open()
                await model.settle()
                try await expectFooter(reading: false)
                #expect(chat.starter.requests.isEmpty)
                (chat.git.stateGate, chat.defaultAccountGate) = (nil, nil)
            }
        }
    }

    /// Minutes of a checkout: the footer says that it still runs and that the window can go, whole, and the card stays
    /// where it is. Cancel stays off: nothing stops a checkout.
    @Test func theFooterSaysACheckoutStillRuns() async throws {
        try await showWindow { window, _, grid in
            let model = try await open(grid, in: window)
            let frame = try #require(Views.shownCardFrame(in: window))
            let (gate, pause) = (TestGate(), TestGate())
            chat.starter.steps = [.paneKept(baseName: "n"), .checkout(isRunning: true)]
            chat.starter.gate = { await gate.wait() }
            chat.checkoutPause = { await pause.wait() }
            Self.commandReturn(in: window)
            await Views.expectSoon { model.isStarting }
            await ControlRoomHosting.poll(timeout: .milliseconds(200)) { false }
            #expect(try Self.lines(inTheCardOf: window).contains { $0.shows("Opens in pane 3.") })
            pause.open()
            await ControlRoomHosting.poll(timeout: .milliseconds(200)) { false }
            let lines = try Self.lines(inTheCardOf: window)
            #expect(lines.contains { $0.shows("Still checking out the worktree") } && lines.contains { $0.shows("in pane 3.") }, "\(lines.map(\.text))")
            // Two lines are 2 pt higher than the buttons beside them, as the longer sentences before it are.
            let now = try #require(Views.shownCardFrame(in: window))
            #expect(now.origin == frame.origin && now.width == frame.width && now.height - frame.height <= 2)
            Self.escape(in: window)
            #expect(grid.dialogs.open != nil && model.isStarting)
            gate.open()
            await Views.expectSoon { grid.dialogs.open == nil }
        }
    }

    /// Chats that come into the grid while the card is open take the pane it promised: the footer names the next one, then
    /// the chat that gives way.
    @Test func theFooterFollowsThePanes() async throws {
        try await showWindow(realPanes: true) { window, controller, grid in
            try await open(grid, in: window)
            #expect(try Self.lines(inTheCardOf: window).contains { $0.shows("Opens in pane 3.") })
            /// A chat starts to work in Workdeck's tmux.
            @MainActor func comes(_ name: String) async throws {
                room.tmux.names[name] = name
                if !room.lists.claude.contains(where: { $0.id == name }) {
                    room.lists.claude.append(ClaudeSession(id: name, cwd: chat.live[0].path, status: .working, since: fixedNow, lastEventAt: fixedNow))
                }
                controller.receive([HookEvent(time: room.now, name: .sessionStart, sessionID: name)], from: .claudeCode)
                await controller.settle()
                await Views.expectSoon("\(name) is in no pane") { grid.grid.slot(of: name) != nil }
                await ControlRoomHosting.poll(timeout: .milliseconds(200)) { false }
            }
            try await comes("hero")
            #expect(grid.grid.slot(of: "hero") == 2)
            #expect(try Self.lines(inTheCardOf: window).contains { $0.shows("Opens in pane 4.") })
            try await comes("docs")
            let promised = try #require(grid.newChatPane(for: .free))
            #expect(promised.replaces != nil)
            let lines = try Self.lines(inTheCardOf: window)
            #expect(lines.contains { $0.shows(ControlRoomText.newChatFooter(promised)) }, "\(promised): \(lines.map(\.text))")
        }
    }

    /// Off a branch the checkout is named as git names it.
    @Test func aDetachedCheckoutHasNoBranchName() {
        #expect(String(ControlRoomText.newChatFolderNote(on: "feature/cli").characters) == "on feature/cli, the files as they are")
        #expect(String(ControlRoomText.newChatFolderNote(on: nil).characters) == "on a detached HEAD, the files as they are")
        #expect(ControlRoomText.newChatBase("feature/cli") == "feature/cli" && ControlRoomText.newChatBase(nil) == "detached HEAD")
    }

    @Test func codexHasNoAccountsToChoose() async throws {
        try await showWindow { window, _, grid in
            let model = try await open(grid, in: window)
            #expect(Self.stop("main", in: window) != nil)
            try Self.press("Codex", in: window)
            #expect(model.agent == .codex)
            await Views.expectSoon("the accounts still show") { Self.stop("main", in: window) == nil }
            #expect(try Self.lines(inTheCardOf: window).contains { $0.shows("Codex uses its own sign-in") })
        }
    }

    @Test func codexThatIsNotOfferedCannotBePicked() async throws {
        chat.codex = .notInstalled
        try await showWindow { window, _, grid in
            let model = try await open(grid, in: window)
            #expect(try Self.lines(inTheCardOf: window).contains { $0.shows("not installed") })
            let codex = try #require(Self.stop("Codex", in: window))
            #expect(!codex.canBecomeKeyView && !codex.isAccessibilityEnabled())
            _ = codex.accessibilityPerformPress()
            #expect(model.agent == .claudeCode)
        }
    }

    /// "62% · resets 1 h 20" as the spec writes it; the weekday once it is a day away, as everywhere in the app.
    @Test func accountsSayHowMuchIsUsed() {
        func text(_ percent: Double?, in minutes: Double = 60, mostLeft: Bool = false) -> String {
            ControlRoomText.accountUse(
                AccountChoice(
                    name: "main", usedPercent: percent, resetsAt: percent.map { _ in fixedNow.addingTimeInterval(minutes * 60) }, isMostLeft: mostLeft
                ),
                now: fixedNow, calendar: Calendar(identifier: .gregorian)
            )
        }
        #expect(text(62, in: 80) == "62% · resets 1 h 20")
        #expect(text(62, in: 125) == "62% · resets 2 h 05")
        #expect(text(62, in: 120) == "62% · resets 2 h")
        #expect(text(91, in: 24.2) == "91% · resets 25 min")
        #expect(text(91, in: 0.1) == "91% · resets 1 min")
        #expect(text(12, mostLeft: true) == "12% · most left")
        // 100 % is an account that is stopped, never one that is nearly so.
        #expect(text(99.7) == "99% · resets 1 h" && text(100) == "100% · resets 1 h" && text(103) == "100% · resets 1 h")
        #expect(text(nil) == "limits not known")
        let out = AccountChoice(name: "main", usedPercent: nil, resetsAt: nil, isMostLeft: false, isSignedIn: false)
        #expect(ControlRoomText.accountUse(out, now: fixedNow) == "not signed in")
        let week = text(40, in: 3 * 24 * 60)
        #expect(week.wholeMatch(of: /40% · resets (Mon|Tue|Wed|Thu|Fri|Sat|Sun)/) != nil, "\(week)")
    }

    /// The artboard's picked cards, `rgba(10, 132, 255, .16)` on the card's `#1F2025` with a `#2F4F7A` line, and the
    /// others; on a light window the system's blue, on a card that is not dark.
    @Test func pickedCardsAreTheArtboardsBlue() async throws {
        for dark in [true, false] {
            try await showWindow(dark: dark) { window, _, grid in
                let model = try await open(grid, in: window)
                await Views.expectSoon { model.account == "work" }
                let picked = [try #require(Self.stop("Claude Code", in: window)), try #require(Self.stop("work", in: window))]
                let others = [try #require(Self.stop("Codex", in: window)), try #require(Self.stop("main", in: window))]
                let search = try #require(Self.search(in: window)).frameInContent
                await ControlRoomHosting.poll(timeout: .milliseconds(100)) { false }
                let pixels = try Pixels(window, dark: dark)
                // The picked project, under the search: beside its tile.
                let row = CGPoint(x: search.minX - 10 + 4, y: search.maxY + 7 + 6 + 16)
                let fills = picked.map { CGPoint(x: $0.frameInContent.minX + 5, y: $0.frameInContent.midY) }
                for point in fills + [row] {
                    if dark {
                        #expect(pixels.isNear((28, 48, 72), at: point), "\(pixels.color(at: point)) at \(point)")
                    } else {
                        let color = pixels.color(at: point)
                        #expect(color.blue > color.red + 25 && color.red > 180, "\(color) at \(point)")
                    }
                }
                for stop in picked + others {
                    let frame = stop.frameInContent
                    let line = pixels.color(at: CGPoint(x: frame.midX, y: frame.minY + 0.25))
                    let isPicked = picked.contains { $0 === stop }
                    if dark {
                        #expect(pixels.isNear(isPicked ? (0x2F, 0x4F, 0x7A) : (0x34, 0x35, 0x3B), at: CGPoint(x: frame.midX, y: frame.minY + 0.25)), "\(line)")
                    } else {
                        #expect(isPicked == (line.blue > line.red + 25), "\(line)")
                    }
                }
                let plain = CGPoint(x: others[0].frameInContent.minX + 5, y: others[0].frameInContent.midY)
                if dark { #expect(pixels.isNear((0x26, 0x27, 0x2D), at: plain), "\(pixels.color(at: plain))") }
                // The bars: blue, orange from 80 %.
                for (name, share, color) in [("main", 0.62, (0x0A, 0x84, 0xFF)), ("dev", 0.91, (0xFF, 0x9F, 0x0A))] where dark {
                    let frame = try #require(Self.stop(name, in: window)).frameInContent
                    let (left, width) = (frame.minX + 11, frame.width - 22)
                    let y = frame.maxY - 8 - 2
                    #expect(pixels.isNear(color, at: CGPoint(x: left + width * share - 4, y: y)), "\(pixels.color(at: CGPoint(x: left + 3, y: y)))")
                    #expect(pixels.isNear((0x3A, 0x3B, 0x42), at: CGPoint(x: left + width * share + 4, y: y)))
                }
            }
        }
    }

    /// Beside each other the agents' cards are as tall as the accounts', with their text at the top.
    @Test func agentsAreAsTallAsAccounts() async throws {
        try await showWindow { window, _, grid in
            try await open(grid, in: window)
            let frames = try ["Claude Code", "Codex", "main", "work", "dev"].map { try #require(Self.stop($0, in: window)).frameInContent }
            #expect(frames.allSatisfy { abs($0.minY - frames[0].minY) < 1 && abs($0.height - frames[0].height) < 1 }, "\(frames)")
            let lines = try Self.lines(inTheCardOf: window)
            let title = try #require(lines.first { $0.shows("Claude Code") })
            #expect(title.frame.minY - frames[0].minY < 14, "text at the top")
        }
    }

    /// Under each other each row keeps its own height; beside each other both take the taller one.
    @Test func underEachOtherTheyKeepTheirHeights() async throws {
        @MainActor final class Sizes { var list: [Int: CGFloat] = [:] }
        @MainActor func heights(in width: CGFloat) async -> [CGFloat] {
            let sizes = Sizes()
            func column(_ height: CGFloat, _ index: Int) -> some View {
                ControlRoomChoiceRow(fillsHeight: true) { Color.clear.frame(height: height) }
                    .onGeometryChange(for: CGSize.self, of: \.size) { size in
                        sizes.list[index] = size.height
                    }
            }
            let host = NSHostingView(rootView: ControlRoomNewChatCardColumns { column(30, 0); column(80, 1) }.frame(width: width))
            host.frame = CGRect(x: 0, y: 0, width: width, height: 400)
            host.layoutSubtreeIfNeeded()
            await ControlRoomHosting.poll(timeout: .milliseconds(100)) { false }
            return [sizes.list[0] ?? -1, sizes.list[1] ?? -1]
        }
        #expect(await heights(in: 640) == [80, 80])
        #expect(await heights(in: 420) == [30, 80])
    }

    /// Two columns, 1 : 2 from the artboard's widths, one under the other where both do not fit; the cards of a row share
    /// it, more rows once they would be too narrow for their limits.
    @Test func theColumnsFollowTheWidth() {
        #expect(ControlRoomNewChatCardColumns.widths(in: 656).map { [$0.agent, $0.account] } == [240, 400])
        #expect(ControlRoomNewChatCardColumns.widths(in: 536).map { [$0.agent, $0.account] } == [200, 320])
        #expect(ControlRoomNewChatCardColumns.widths(in: 535) == nil)
        #expect(ControlRoomChoiceRow.columns(for: 3, in: 400) == 3)
        #expect(ControlRoomChoiceRow.columns(for: 2, in: 400) == 2)
        #expect(ControlRoomChoiceRow.columns(for: 2, in: 240) == 2)
        #expect(ControlRoomChoiceRow.columns(for: 5, in: 400) == 3)
        #expect(ControlRoomChoiceRow.columns(for: 1, in: 40) == 1)
    }

    /// The longest name Workdeck suggests, 40 characters, shows whole in its field.
    @Test func theBranchFieldHoldsTheLongestSuggestion() async throws {
        try await showWindow { window, _, grid in
            let model = try await open(grid, in: window)
            let name = "build-the-review-screen-for-the-settings"
            try #require(name.count == GitCheckout.maxSuggestion)
            model.message = "Build the review screen for the settings, in the same style"
            model.place = .worktree
            // From a branch with a name as long.
            model.baseBranch = "feature/" + name
            await model.settle()
            await Views.expectSoon { Self.branchField(in: window)?.stringValue == name }
            let field = try #require(Self.branchField(in: window))
            let needed = try #require(field.cell).cellSize.width
            #expect(field.bounds.width >= needed, "\(field.bounds.width) for \(needed)")
            #expect(try Self.lines(inTheCardOf: window).contains { $0.shows(name) })
            #expect(abs(try #require(Views.shownCardFrame(in: window)).width - 700) < 1)
        }
    }

    /// A project's name as long as its row leaves its path room: cut, both can still be read.
    @Test func aLongProjectNameLeavesItsPathRoom() async throws {
        let name = "client-portal-" + String(repeating: "with-a-very-long-name-", count: 6) + "end"
        chat.chats = [try chat.folder(name, minutesAgo: 9)]
        try await showWindow { window, _, grid in
            let model = try await open(grid, in: window)
            for key in "portal" { Self.type(key, in: window) }
            await Views.expectSoon { model.shownProjects.count == 1 && model.project?.name == name }
            await ControlRoomHosting.poll(timeout: .milliseconds(200)) { false }
            let search = try #require(Self.search(in: window)).frameInContent
            let row = try Self.lines(inTheCardOf: window).filter { $0.frame.midY > search.maxY + 8 && $0.frame.midY < search.maxY + 44 }
            let start = PathText.abbreviated(chat.chats[0].path).prefix(8)
            #expect(row.contains { $0.shows("client-portal") } && row.contains { $0.shows(String(start)) }, "\(row.map(\.text))")
            let card = try #require(Views.shownCardFrame(in: window))
            #expect(row.allSatisfy { $0.frame.maxX < card.maxX - 22 })
        }
    }

    // MARK: Keys

    /// An input method composes in a field while agents work, which draws the card again up to four times a second: what it
    /// composes stays as it is, and what it confirms is there once.
    @Test func aCompositionSurvivesTheCardsRedraws() async throws {
        try await showWindow(realPanes: true) { window, controller, grid in
            let model = try await open(grid, in: window)
            model.place = .worktree
            await Views.expectSoon { Self.branchField(in: window) != nil }
            /// An agent's event, and the card drawn again with it.
            @MainActor func agentWorks() async throws {
                let asked = panes.asked
                room.lists.claude[0].status = room.lists.claude[0].status == .working ? .waiting : .working
                controller.receive([HookEvent(time: room.now, name: .preToolUse, sessionID: "review")], from: .claudeCode)
                await controller.settle()
                await Views.expectSoon("the card was not drawn again") { panes.asked > asked }
                await ControlRoomHosting.poll(timeout: .milliseconds(100)) { false }
            }
            let fields: [(String, () -> NSView?, () -> String)] = [
                ("the message", { Self.message(in: window) }, { model.message }),
                ("the branch", { Self.branchField(in: window) }, { model.branchName }),
                ("the search", { Self.search(in: window) }, { model.query }),
            ]
            let none = NSRange(location: NSNotFound, length: 0)
            for (name, field, text) in fields {
                let view: NSView = try #require(field())
                window.makeFirstResponder(view)
                let editor = try #require(window.firstResponder as? NSTextView)
                editor.selectAll(nil)
                Self.type("a", in: window)
                await Views.expectSoon { text() == "a" }
                editor.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: none)
                try await agentWorks()
                #expect(editor.hasMarkedText() && editor.string == "aに", "\(name): \(editor.string)")
                editor.setMarkedText("日本", selectedRange: NSRange(location: 0, length: 2), replacementRange: none)
                try await agentWorks()
                #expect(editor.hasMarkedText() && editor.selectedRange() == NSRange(location: 1, length: 2), "\(name): \(editor.string)")
                editor.insertText("日本", replacementRange: none)
                await Views.expectSoon("\(name): \(text())") { text() == "a日本" }
                try await agentWorks()
                #expect(!editor.hasMarkedText() && editor.string == "a日本", "\(name): \(editor.string)")
                #expect(window.firstResponder === editor)
            }
        }
    }

    @Test func commandNOpensItAndTypingGoesToItsSearch() async throws {
        try await showWindow { window, _, grid in
            let review = try #require(Views.terminal(in: window, slot: 0, grid: grid))
            Views.click(review, in: window)
            await Views.expectSoon { grid.keyboardSlot == 0 }
            await Views.expectSoon("the echoing client did not start") { Views.screen(of: review).contains("ready") }
            Self.commandN(in: window)
            let model = try #require(Self.model(grid))
            #expect(model.target == .free)
            // The project of the chat that had the keyboard.
            #expect(model.project?.name == "Workdeck")
            await Views.expectSoon("the search did not take the keyboard") { Self.searchHasKeyboard(in: window) }
            for key in "land" { Self.type(key, in: window) }
            await Views.expectSoon("typing did not reach the search") { model.query == "land" }
            let opening = grid.dialogs.openings
            Self.commandN(in: window)
            #expect(grid.dialogs.openings == opening && Self.model(grid) === model, "⌘N opened another card over it")
            await ControlRoomHosting.poll(timeout: .milliseconds(200)) { false }
            #expect(!Views.screen(of: review).contains("<"), "a key reached the pane under the card")
            Self.escape(in: window)
            #expect(grid.dialogs.open == nil)
            await Views.expectSoon("the pane did not get the keyboard back") { grid.keyboardSlot == 0 && window.firstResponder === review }

            // Over the picker it takes its place, as any card does.
            grid.openPicker(for: 1)
            await Views.expectSoon { Views.pickerHasKeyboard(in: window) }
            Self.commandN(in: window)
            #expect(Self.model(grid)?.target == .free && grid.pickerSlot == nil)
        }
    }

    /// ↑↓ in the search move the pick over the rows, held at both ends, and show the row; what is typed picks its first
    /// match, so Return starts the project that shows.
    @Test func theSearchPicksTheProject() async throws {
        for index in 4..<12 { chat.chats.append(try chat.folder("older-\(index)", minutesAgo: Double(index))) }
        try await showWindow { window, _, grid in
            let model = try await open(grid, in: window)
            await model.settle()
            try #require(model.shownProjects.count == 11 && model.project?.name == "Workdeck")
            let rows = try #require(Self.projectRows(in: window))
            #expect(abs(rows.frame.height - 108) < 1, "\(rows.frame.height)")
            Self.arrow(.up, in: window)
            #expect(model.project?.name == "Workdeck")
            for name in ["api-server", "landing", "older-4"] {
                Self.arrow(.down, in: window)
                #expect(model.project?.name == name)
            }
            await Views.expectSoon("the picked row did not scroll into view") { rows.contentView.bounds.minY > 20 }
            for _ in 0..<20 { Self.arrow(.down, in: window) }
            #expect(model.project?.name == "older-11")

            for key in "api" { Self.type(key, in: window) }
            await Views.expectSoon { model.query == "api" }
            #expect(model.project?.name == "api-server")
            await model.settle()
            for key in "zz" { Self.type(key, in: window) }
            await Views.expectSoon { model.query == "apizz" }
            // Nothing matches: the project picked last is not on screen, so it is not started.
            #expect(model.shownProjects.isEmpty && model.project?.name == "api-server" && model.canStart)
            Self.return(in: window)
            await ControlRoomHosting.poll(timeout: .milliseconds(200)) { false }
            #expect(chat.starter.requests.isEmpty && grid.dialogs.open != nil)
            #expect(try Self.lines(inTheCardOf: window).contains { $0.shows("No project matches") })
        }
    }

    /// Tab goes round the card's controls in the order they are drawn; Space picks, and the pick is what VoiceOver
    /// reads as selected.
    @Test func tabReachesEveryChoiceAndSpacePicksIt() async throws {
        try await showWindow { window, _, grid in
            let model = try await open(grid, in: window)
            @MainActor func tab(through order: [String]) throws {
                for name in order {
                    Self.tab(in: window)
                    let place = String(describing: window.firstResponder)
                    let stop = try #require(window.firstResponder as? ControlRoomCardStop.Stop, "Tab went to \(place) instead of \(name)")
                    #expect(stop.accessibilityLabel()?.hasPrefix(name) == true, "\(stop.accessibilityLabel() ?? "") instead of \(name)")
                }
            }
            try tab(through: ["Choose a folder", "Other Macs", "Claude Code", "Codex", "main", "work", "dev", "Project folder", "Worktree", "Use a worktree"])
            Self.tab(in: window)
            let message = try #require(Self.message(in: window))
            #expect(window.firstResponder === message)
            // A worktree has its branch there: the list's button, the new one's name and where it starts.
            model.place = .worktree
            await Views.expectSoon { Self.branchField(in: window) != nil }
            window.makeFirstResponder(Self.stop("Project folder", in: window))
            try tab(through: ["Worktree", "Branch, New branch"])
            Self.tab(in: window)
            let field = try #require(Self.branchField(in: window)?.currentEditor())
            #expect(window.firstResponder === field)
            try tab(through: ["Where the new branch starts, main"])
            Self.tab(in: window)
            #expect(window.firstResponder === message)
            model.place = .folder
            await Views.expectSoon { Self.branchField(in: window) == nil }
            Self.tab(in: window)
            #expect(Self.searchHasKeyboard(in: window), "Tab did not go round")

            for (name, picked) in [("Codex", { model.agent == .codex }), ("Claude Code", { model.agent == .claudeCode }),
                                   ("dev", { model.account == "dev" }), ("Worktree", { model.place == .worktree })] as [(String, () -> Bool)] {
                await Views.expectSoon { Self.stop(name, in: window) != nil }
                let stop = try #require(Self.stop(name, in: window))
                window.makeFirstResponder(stop)
                Self.type(" ", in: window)
                #expect(picked(), "Space did not pick \(name)")
                await Views.expectSoon("\(name) does not read as selected") { stop.accessibilityValue() as? Int == 1 }
                #expect(window.firstResponder === stop)
            }
            #expect(Self.stop("main", in: window)?.accessibilityValue() as? Int == 0)
            #expect(grid.dialogs.open != nil && chat.starter.requests.isEmpty)
        }
    }

    /// Clicks pick too, and leave the keyboard where it is.
    @Test func aClickPicksAndLeavesTheKeyboard() async throws {
        try await showWindow { window, _, grid in
            let model = try await open(grid, in: window)
            for (name, picked) in [("dev", { model.account == "dev" }), ("Codex", { model.agent == .codex })] as [(String, () -> Bool)] {
                Views.click(at: try #require(Self.stop(name, in: window)).frameInContent.center, in: window)
                await Views.expectSoon("a click did not pick \(name)") { picked() }
            }
            let landing = try #require(try Self.lines(inTheCardOf: window).first { $0.shows("landing") })
            Views.click(at: landing.frame.center, in: window)
            await Views.expectSoon("a click did not pick the project") { model.project?.name == "landing" }
            #expect(Self.searchHasKeyboard(in: window))
        }
    }

    /// Return in the message is a line break, ⌘↩ the start.
    @Test func whatIsTypedIsWhatStarts() async throws {
        try await showWindow { window, _, grid in
            let model = try await open(grid, in: window)
            model.place = .worktree
            await Views.expectSoon { Self.branchField(in: window) != nil }
            let field = try #require(Self.branchField(in: window))
            window.makeFirstResponder(field)
            field.currentEditor()?.selectAll(nil)
            for key in "fix/x" { Self.type(key, in: window) }
            await Views.expectSoon { model.branchName == "fix/x" }
            let message = try #require(Self.message(in: window))
            window.makeFirstResponder(message)
            for key in "Go -- \"on\"" { Self.type(key, in: window) }
            Self.return(in: window)
            Self.type("b", in: window)
            await Views.expectSoon("\(model.message)") { model.message == "Go -- \"on\"\nb" }
            #expect(chat.starter.requests.isEmpty)
            await model.settle()
            Self.commandReturn(in: window)
            await Views.expectSoon { !chat.starter.requests.isEmpty }
            #expect(chat.starter.requests.map(\.message) == ["Go -- \"on\"\nb"])
            #expect(chat.starter.requests.map(\.worktree) == [.new(branch: "fix/x", from: nil)])
        }
    }

    /// "Choose a folder…" by its key and by a click; a panel that is cancelled changes nothing.
    @Test func aFolderCanBeChosen() async throws {
        try await showWindow { window, _, grid in
            let model = try await open(grid, in: window)
            let link = try #require(Self.stop("Choose a folder", in: window))
            window.makeFirstResponder(link)
            Self.type(" ", in: window)
            await Views.expectSoon { folders.asked == 1 }
            #expect(model.project?.name == "Workdeck")
            folders.answer = URL(filePath: try chat.folder("elsewhere", minutesAgo: 0).path)
            Views.click(at: link.frameInContent.center, in: window)
            await Views.expectSoon("the folder was not picked") { model.project?.name == "elsewhere" }
            #expect(folders.asked == 2)
        }
    }

    // MARK: Its ways in

    @Test func thePlusOpensItOnItsRepository() async throws {
        try await showWindow { window, controller, grid in
            let list = try #require(window.contentView.flatMap { Views.views(NSTableView.self, in: $0).first })
            let content = try #require(window.contentView)
            // The rows: Everyone, then each repository's header over its chats.
            let groups = ControlRoomGroup.groups(controller.live)
            let index = try #require(groups.firstIndex { $0.project == "api-server" })
            let row = 1 + groups[..<index].reduce(0) { $0 + 1 + $1.chats.count }
            let rect = list.convert(list.rect(ofRow: row), to: content)
            // From the count to the name, until the + is found.
            for fromTrailing in stride(from: CGFloat(20), to: 90, by: 6) where grid.dialogs.open == nil {
                Views.click(at: CGPoint(x: rect.maxX - fromTrailing, y: rect.midY), in: window)
                await ControlRoomHosting.poll(timeout: .milliseconds(30)) { grid.dialogs.open != nil }
            }
            let model = try #require(Self.model(grid), "no + in the header")
            #expect(model.project?.name == "api-server" && model.target == .free)
        }
    }

    /// Under the pointer the + shows before the count, which stays where it is.
    @Test func thePlusShowsUnderThePointer() throws {
        let width: CGFloat = 220
        func inked(hovering: Bool) throws -> [CGFloat] {
            let header = ControlRoomRepositoryHeader(project: "api-server", count: 2, onNew: {}, isHovering: hovering)
            let pixels = try #require(ControlRoomPixels(header, width: width))
            return stride(from: 110, to: width, by: 0.5).filter { x in
                stride(from: CGFloat(0), to: pixels.size.height, by: 0.5).contains { pixels.alpha(at: CGPoint(x: x, y: $0)) > 0.3 }
            }
        }
        let (resting, hovered) = (try inked(hovering: false), try inked(hovering: true))
        let countStart = try #require(resting.first)
        #expect(countStart > 195 && resting == hovered.filter { $0 >= countStart })
        let plus = hovered.filter { $0 < countStart }
        #expect((plus.last ?? 0) - (plus.first ?? 0) > 6 && (plus.last ?? 0) < countStart - 8, "\(plus)")
    }

    @Test func anEmptyPaneOffersANewChatHere() async throws {
        // Panes 3 and 4 are pinned and empty, kept so; with no chat in tmux every pane is.
        for hasChats in [true, false] {
            let room = ControlRoomFixture()
            try await showWindow(room: room, inTmux: hasChats) { window, controller, grid in
                await controller.settle()
                let slot = 2
                await Views.expectSoon {
                    let content = ControlRoomEmptyPane.content(hasReadTmux: controller.hasReadTmux, tmuxChats: controller.tmuxChats.count)
                    return content == (hasChats ? .empty : .startInTmux)
                }
                let shown = try Self.lines(in: window).filter { $0.shows("New chat here") }
                #expect(shown.count == (hasChats ? 2 : 4), "\(shown.map(\.text))")
                #expect(try Self.lines(in: window).filter { $0.shows("Show a chat") }.count == (hasChats ? 2 : 0))
                // Pane 3's: the first in the grid's lower row.
                let lowest = try #require(shown.map(\.frame.minY).max())
                let button = try #require(shown.filter { $0.frame.minY > lowest - 5 }.min { $0.frame.minX < $1.frame.minX })
                Views.click(at: button.frame.center, in: window)
                await Views.expectSoon("the button did not open the card") { grid.dialogs.open != nil }
                #expect(Self.model(grid)?.target == .slot(slot))
            }
        }
    }

    @Test func thePickerOffersANewChatForItsPane() async throws {
        try await showWindow { window, _, grid in
            for byKey in [true, false] {
                grid.openPicker(for: 2)
                await Views.expectSoon { Views.pickerHasKeyboard(in: window) }
                if byKey {
                    // Two chats, then the bottom row's.
                    for _ in 0..<2 { Self.arrow(.down, in: window) }
                    try #require(Views.pickerField(in: window)?.currentEditor()).doCommand(by: #selector(NSResponder.insertNewline(_:)))
                } else {
                    let button = try #require(try Self.lines(in: window).filter { $0.shows("New chat here") }.first { line in
                        // In the picker, on the row of "Leave pane 3 empty".
                        (try? Self.lines(in: window).contains { $0.shows("Leave pane 3 empty") && abs($0.frame.midY - line.frame.midY) < 4 }) == true
                    })
                    Views.click(at: button.frame.center, in: window)
                }
                await Views.expectSoon("the picker did not open the card") { grid.dialogs.open != nil }
                #expect(Self.model(grid)?.target == .slot(2) && grid.pickerSlot == nil)
                #expect(grid.grid.session(in: 2) == nil)
                await Views.expectSoon { Self.searchHasKeyboard(in: window) }
                Self.escape(in: window)
                await Views.expectSoon { Views.shownCard(in: window) == nil }
            }
        }
    }

    /// The app gives what the card reads; without it, as in the other suites' windows, nothing opens.
    @Test func withoutItsSourcesNothingOpens() async throws {
        let controller = room.makeController()
        let grid = room.makeGrid(for: controller, defaults: defaults)
        #expect(!grid.openNewChat() && grid.dialogs.open == nil)
        grid.openPicker(for: 1)
        grid.choose(.newChat)
        #expect(grid.pickerSlot == nil && grid.dialogs.open == nil)
    }

    // MARK: The start

    /// From ⌘↩ to the pane: the card goes, and the new chat's pane has the keyboard.
    @Test func startPutsTheChatInItsPaneWithTheKeyboard() async throws {
        try await showWindow(realStarter: true) { window, _, grid in
            Views.click(try #require(Views.terminal(in: window, slot: 0, grid: grid)), in: window)
            await Views.expectSoon { grid.keyboardSlot == 0 }
            #expect(grid.openNewChat(target: .slot(1)))
            let model = try #require(Self.model(grid))
            await Views.expectSoon { Self.searchHasKeyboard(in: window) }
            await model.settle()
            #expect(model.canStart)
            Self.commandReturn(in: window)
            await Views.expectSoon("the card stayed") { grid.dialogs.open == nil }
            let name = try #require(room.tmux.started.first)
            #expect(grid.grid.session(in: 1) == name)
            await Views.expectSoon("the new chat's pane has no keyboard") {
                grid.keyboardSlot == 1 && window.firstResponder === Views.terminal(in: window, slot: 1, grid: grid)
            }
            #expect(room.tmux.openedInTerminal.isEmpty)
        }
    }

    /// No card waits for the chat any more (⌘W, then the window again), and the pane it comes back to is typed in: its new
    /// terminal does not get the rest, the list does.
    @Test func aChatThatComesByItselfLeavesTheKeyboardToTheList() async throws {
        try await showWindow { window, _, grid in
            #expect(grid.beginMove(of: "api", in: 1, as: "api") == nil)
            let old = try #require(Views.terminal(in: window, slot: 1, grid: grid))
            Views.click(old, in: window)
            await Views.expectSoon { grid.keyboardSlot == 1 && window.firstResponder === old }
            #expect(grid.show(session: "api", isNew: true))
            await Views.expectSoon("the pane kept its old terminal") { Views.terminal(in: window, slot: 1, grid: grid).map { $0 !== old } ?? false }
            await ControlRoomHosting.poll(timeout: .milliseconds(200)) { false }
            #expect(window.firstResponder is NSTableView, "\(String(describing: window.firstResponder))")
            #expect(grid.keyboardSlot == nil && grid.focusRequest == nil)
            grid.finishMove(of: "api")
        }
    }

    /// Until the start is over nothing in the card changes or closes it; what failed is said in the card, and what was
    /// typed and the keyboard stay.
    @Test func anErrorShowsAndTheFieldsStay() async throws {
        let gate = TestGate()
        chat.starter.gate = { await gate.wait() }
        chat.starter.results = [.failure(.notStarted(worktree: nil))]
        try await showWindow { window, _, grid in
            let model = try await open(grid, in: window)
            for key in "work" { Self.type(key, in: window) }
            await Views.expectSoon { model.query == "work" }
            model.message = "Review the feed"
            await model.settle()
            let cancel = try #require(try Self.lines(inTheCardOf: window).first { $0.shows("Cancel") })
            Self.return(in: window)
            await Views.expectSoon { model.isStarting }
            await Views.expectSoon("the search still takes typing") { Self.search(in: window)?.isEnabled == false }
            #expect(Self.message(in: window)?.isEditable == false)
            Self.escape(in: window)
            Self.commandReturn(in: window)
            Views.click(at: cancel.frame.center, in: window)
            grid.dialogs.dimClicked()
            #expect(grid.dialogs.open != nil, "the card closed while its chat starts")
            #expect(try !Self.lines(inTheCardOf: window).contains { $0.shows("Start chat") }, "no progress on the button")
            gate.open()
            await Views.expectSoon { model.error != nil }
            await ControlRoomHosting.poll(timeout: .milliseconds(100)) { false }
            #expect(try Self.lines(inTheCardOf: window).contains { $0.shows("The chat could not be started.") })
            #expect(grid.dialogs.open != nil && model.message == "Review the feed" && model.query == "work")
            #expect(Self.message(in: window)?.string == "Review the feed" && chat.starter.requests.count == 1)
            await Views.expectSoon("the search did not get the keyboard back") { Self.searchHasKeyboard(in: window) }
            // The next try starts it.
            Self.return(in: window)
            await Views.expectSoon { grid.dialogs.open == nil }
            #expect(chat.starter.requests.count == 2)
        }
    }

    /// The blue line says where the keyboard is: a field that is off while the chat starts has none.
    @Test func aFieldThatIsOffHasNoBlueLine() async throws {
        for isSearch in [true, false] {
            let gate = TestGate()
            chat.starter.gate = { await gate.wait() }
            chat.starter.results = [.failure(.notStarted(worktree: nil))]
            try await showWindow { window, _, grid in
                let model = try await open(grid, in: window)
                model.place = .worktree
                await Views.expectSoon { Self.branchField(in: window) != nil }
                let field = try #require(isSearch ? Self.search(in: window) : Self.branchField(in: window))
                window.makeFirstResponder(field)
                // The middle of the box's top line.
                let box = field.frameInContent.insetBy(dx: -10, dy: -7)
                @MainActor func isBlue() throws -> Bool {
                    let color = try Pixels(window, dark: true).color(at: CGPoint(x: box.midX, y: box.minY + 0.25))
                    return color.blue > color.red + 100
                }
                await ControlRoomHosting.poll(timeout: .milliseconds(100)) { false }
                #expect(try isBlue())
                Self.return(in: window)
                await Views.expectSoon { model.isStarting && !field.isEnabled }
                await ControlRoomHosting.poll(timeout: .milliseconds(100)) { false }
                #expect(try !isBlue(), "a field that is off looks as if it had the keyboard")
                gate.open()
                await Views.expectSoon { model.error != nil && field.currentEditor() === window.firstResponder }
                await ControlRoomHosting.poll(timeout: .milliseconds(100)) { false }
                #expect(try isBlue())
            }
        }
    }

    /// The error can hold the path of a worktree that was left: it is selected to be copied, and the card's keys go on.
    @Test func theErrorCanBeSelectedAndTheKeysStayTheCards() async throws {
        let worktree = URL(filePath: "/Users/test/Development/Workdeck/.claude/worktrees/review")
        chat.starter.results = [.failure(.notStarted(worktree: worktree)), .failure(.notStarted(worktree: worktree))]
        try await showWindow { window, _, grid in
            Views.click(try #require(Views.terminal(in: window, slot: 0, grid: grid)), in: window)
            await Views.expectSoon { grid.keyboardSlot == 0 }
            let model = try await open(grid, in: window)
            let error = ChatStartError.notStarted(worktree: worktree).message
            @MainActor func select() async throws -> NSTextView {
                let label = try #require(window.contentView.flatMap { content in
                    Views.views(NSTextField.self, in: content).first { $0.stringValue == error }
                }, "the error cannot be selected")
                #expect(!label.isEditable && !label.canBecomeKeyView, "Tab stops at the error")
                label.selectText(nil)
                let editor = try #require(window.firstResponder as? NSTextView)
                #expect((editor.string as NSString).substring(with: editor.selectedRange()) == error)
                // The card's hold on the keyboard leaves it.
                await ControlRoomHosting.poll(timeout: .milliseconds(200)) { false }
                #expect(window.firstResponder === editor && editor.selectedRange().length > 0)
                return editor
            }
            Self.return(in: window)
            await Views.expectSoon { model.error == error }
            await Views.expectSoon { Self.searchHasKeyboard(in: window) }
            await ControlRoomHosting.poll(timeout: .milliseconds(100)) { false }
            let shown = try Self.lines(inPiecesOfTheCardOf: window).map(\.text).joined()
            #expect(shown.contains("worktrees/review"), "\(shown)")
            let editor = try await select()
            Self.type("x", in: window)
            #expect(editor.string == error && model.query.isEmpty && model.message.isEmpty)
            // Tab goes on, round to the card's first control; Return starts, Esc cancels.
            Self.tab(in: window)
            #expect(Self.searchHasKeyboard(in: window))
            _ = try await select()
            Self.return(in: window)
            await Views.expectSoon("Return did not start") { chat.starter.requests.count == 2 && model.error == error }
            await ControlRoomHosting.poll(timeout: .milliseconds(200)) { false }
            _ = try await select()
            Self.escape(in: window)
            #expect(grid.dialogs.open == nil)
            await Views.expectSoon("the pane did not get the keyboard back") {
                window.firstResponder === Views.terminal(in: window, slot: 0, grid: grid)
            }
        }
    }

    /// As long as an error gets, git's reason and what is left, it shows whole over the footer, in the smallest window too.
    @Test func aLongErrorShowsWhole() async throws {
        chat.starter.results = [.failure(Self.longError)]
        try await showWindow(CGSize(width: ControlRoomWindow.minWidth, height: 600)) { window, _, grid in
            let model = try await open(grid, in: window)
            Self.return(in: window)
            await Views.expectSoon { model.error != nil }
            await ControlRoomHosting.poll(timeout: .milliseconds(200)) { false }
            let frame = try #require(Views.shownCardFrame(in: window))
            let area = try #require(Views.detailFrame(in: window))
            #expect(frame.maxY <= area.maxY - 19, "\(frame) in \(area)")
            let label = try #require(window.contentView.flatMap { Views.views(ControlRoomCardError.Label.self, in: $0).first })
            #expect(frame.contains(label.frameInContent))
            label.maximumNumberOfLines = 0
            #expect(label.bounds.height >= label.intrinsicContentSize.height, "\(label.bounds) cuts \(label.intrinsicContentSize)")
            let lines = try Self.lines(inTheCardOf: window)
            let footer = try #require(lines.first { $0.shows("Opens in pane 3.") })
            #expect(lines.contains { $0.shows("Start chat") } && label.frameInContent.maxY <= footer.frame.minY + 2)
        }
    }

    private static let longError = ChatStartError.noWorktree(GitError(
        message: GitCheckout.reason(from: "fatal: could not check out the branch: " + String(repeating: "a hook of this repository refused it, ", count: 12))
            + "\nWorkdeck left the folder /Users/test/Development/xcodeProjects/Workdeck/.claude/worktrees/"
            + "build-the-review-screen-for-the-settings and the branch 'build-the-review-screen-for-the-settings' in place."
    ))

    /// A click on the dim cancels until a first message is typed.
    @Test func aTypedMessageKeepsTheCardOpen() async throws {
        try await showWindow { window, _, grid in
            let model = try await open(grid, in: window)
            model.message = "a"
            grid.dialogs.dimClicked()
            #expect(grid.dialogs.open != nil)
            model.message = ""
            grid.dialogs.dimClicked()
            #expect(grid.dialogs.open == nil)
        }
    }

    /// The window closed while the chat started, and another card was opened: the start's end is not that card's.
    @Test func aLateStartClosesNoOtherCard() async throws {
        let gate = TestGate()
        chat.starter.gate = { await gate.wait() }
        try await showWindow { window, controller, grid in
            let model = try await open(grid, in: window)
            await model.settle()
            Self.commandReturn(in: window)
            await Views.expectSoon { !chat.starter.requests.isEmpty }
            grid.windowOpenChanged(false)
            #expect(grid.dialogs.open == nil, "the card outlived its window")
            grid.windowOpenChanged(true)
            try #require(grid.openNewChat())
            let other = Self.model(grid)
            gate.open()
            await Views.expectSoon { !model.isStarting }
            await ControlRoomHosting.poll(timeout: .milliseconds(100)) { false }
            #expect(other != nil && Self.model(grid) === other)
        }
    }

    @Test func withoutTmuxTheFooterSaysHowToInstallIt() async throws {
        chat.isTmuxAvailable = false
        try await showWindow { window, _, grid in
            let model = try await open(grid, in: window)
            await model.settle()
            #expect(try Self.lines(inTheCardOf: window).contains { $0.shows("brew install tmux") })
            Self.commandReturn(in: window)
            #expect(grid.dialogs.open != nil && chat.starter.requests.isEmpty)
        }
    }

    // MARK: Its place

    /// The narrowest window, 600 pt tall: the card stays inside it, its rows scroll and its buttons stay, and Tab shows
    /// what it goes to.
    @Test func aNarrowWindowFitsTheCard() async throws {
        try await showWindow(CGSize(width: ControlRoomWindow.minWidth, height: 600)) { window, _, grid in
            try await open(grid, in: window)
            await Views.expectSoon { Self.stop("Project folder", in: window) != nil }
            let frame = try #require(Views.shownCardFrame(in: window))
            let area = try #require(Views.detailFrame(in: window))
            #expect(frame.minX >= area.minX + 19 && frame.maxX <= area.maxX - 19 && frame.maxY <= area.maxY - 19, "\(frame) in \(area)")
            let lines = try Self.lines(inTheCardOf: window)
            #expect(lines.contains { $0.shows("Start chat") } && lines.contains { $0.shows("Opens in pane 3.") })
            #expect(!lines.contains { $0.shows("FIRST MESSAGE") }, "the card does not scroll")
            Self.tab(.shift, in: window)
            let message = try #require(Self.message(in: window))
            #expect(window.firstResponder === message)
            await Views.expectSoon("the message is still under the fold") {
                message.visibleRect.height > 40 && frame.contains(message.convert(message.visibleRect, to: window.contentView))
            }
        }
    }

    // MARK: For a look

    /// `WORKDECK_CONTROL_ROOM_RENDER=<folder>`: the card over its window for a look against the artboard, dark and light.
    @Test(.enabled(if: ControlRoomHosting.renderFolder != nil))
    func renderTheNewChatCardForALook() async throws {
        let folder = try #require(ControlRoomHosting.renderFolder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for dark in [true, false] {
            for (name, size) in [("full", CGSize(width: 1400, height: 900)), ("small", CGSize(width: 940, height: 600))] {
                chat.starter.results = []
                chat.codex = .offered
                chat.names = [chat.root.appending(path: "Workdeck").path: "Docs pass for the CLI"]
                chat.git.branchList = [GitBranch(name: "main"), GitBranch(name: "review")]
                try await showWindow(size, dark: dark) { window, _, grid in
                    @MainActor func write(_ state: String) async throws {
                        await ControlRoomHosting.poll(timeout: .milliseconds(400)) { false }
                        let rep = try ControlRoomComposerViewTests.snapshot(window)
                        let url = folder.appending(path: "new-chat-\(name)-\(state)-\(dark ? "dark" : "light").png")
                        try #require(rep.representation(using: .png, properties: [:])).write(to: url)
                    }
                    let model = try await open(grid, in: window)
                    await model.settle()
                    try await write("opened")
                    model.message = "Build the review screen for /settings, same style as the settings rows."
                    model.place = .worktree
                    await model.settle()
                    try await write("worktree")
                    model.branchName = "review"
                    try await write("worktree-taken")
                    model.branchPick = .existing("review")
                    try await write("worktree-existing")
                    model.branchPick = .new
                    model.branchName = "review-screen"
                    chat.starter.results = [.failure(.noWorktree(GitError(message: "fatal: '.claude/worktrees/review' already exists")))]
                    let gate = TestGate()
                    chat.starter.gate = { await gate.wait() }
                    Self.commandReturn(in: window)
                    try await write("starting")
                    gate.open()
                    await Views.expectSoon { model.error != nil }
                    try await write("error")
                    chat.starter.results = [.failure(Self.longError)]
                    await model.start()
                    try await write("error-long")
                    let asked = TestGate()
                    chat.git.stateGate = { _ in await asked.wait() }
                    model.movePick(by: 1)
                    try await write("reading")
                    asked.open()
                    chat.git.stateGate = nil
                    await model.settle()
                    model.agent = .codex
                    try await write("codex")
                    chat.starter.gate = nil
                    grid.dialogs.close()
                    chat.codex = .off
                    chat.pane = NewChatPane(number: 3, replaces: "landing › Hero variants")
                    try await open(grid, in: window)
                    Self.tab(in: window)
                    Self.tab(in: window)
                    try await write("codex-off")
                    grid.dialogs.close()
                    grid.openPicker(for: 2)
                    await Views.expectSoon { Views.pickerHasKeyboard(in: window) }
                    try await write("picker")
                    grid.finishPicker()
                    try await write("panes")
                }
            }
        }
    }

    // MARK: Helpers

    /// Control Room's window as the artboard has it: chats in three repositories, two of them in panes 1 and 2, panes 3
    /// and 4 empty and pinned. The card's own sources are `chat`'s, its start too unless `realStarter`, and what it
    /// reads of the window unless `realPanes`: then an agent's event draws it again, and panes 3 and 4 are automatic.
    func showWindow(
        _ size: CGSize = CGSize(width: 1400, height: 900), room fixture: ControlRoomFixture? = nil, dark: Bool = true, inTmux: Bool = true,
        inGit: Bool = true, realStarter: Bool = false, realPanes: Bool = false,
        _ body: (NSWindow, ControlRoomController, ControlRoomGridController) async throws -> Void
    ) async throws {
        let fixture = fixture ?? room
        let projects = [try chat.folder("Workdeck", minutesAgo: 1), try chat.folder("api-server", minutesAgo: 2), try chat.folder("landing", minutesAgo: 3)]
        chat.live = projects
        if inGit { projects.forEach { chat.checkOut($0) } }
        chat.accounts = [
            Self.usage("main", 62, resetsIn: 80), Self.usage("work", 12, resetsIn: 200), Self.usage("dev", 91, resetsIn: 25),
        ]
        fixture.lists.claude = zip(["review", "api", "hero"], projects).map { id, project in
            ClaudeSession(id: id, cwd: project.path, status: .working, since: fixedNow, lastEventAt: project.lastUsed)
        }
        fixture.tmux.names = inTmux ? ["review": "review", "api": "api"] : [:]
        ControlRoomGridStore(defaults: defaults).save(ControlRoomGrid(layout: .twoByTwo, slots: [], pinned: realPanes ? [0, 1] : [0, 1, 2, 3]))
        let controller = fixture.makeController()
        let grid = fixture.makeGrid(for: controller, defaults: defaults)
        if inTmux {
            grid.place("review", in: 0)
            grid.place("api", in: 1)
        }
        fixture.tmux.showsInControlRoom = { grid.show(session: $0, isNew: $1) }
        let starter: (any ChatStarting)? = realStarter
            ? ChatStarter(tmux: fixture.tmux, git: chat.git, panes: grid, accounts: { [.main(home: URL(filePath: "/Users/test"))] },
                          codexBinary: { nil }, log: { _ in })
            : nil
        grid.newChatSources = { [chat, panes] in
            var sources = chat.sources
            sources.version = { $0 == .codex ? "0.98.0" : "2.1.354" }
            if realPanes {
                sources.liveChatCount = { controller.live.count }
                sources.pane = {
                    panes.asked += 1
                    return grid.newChatPane(for: $0)
                }
            }
            if let starter {
                sources.starter = starter
                sources.accounts = { [Self.usage("main", 62, resetsIn: 80)] }
            }
            return sources
        }
        let view = ControlRoomWindow(controller: controller, grid: grid)
            .environment(\.controlRoomPaneTmux, Views.echoingClient)
            .environment(\.controlRoomNewChatSystem, ControlRoomNewChatSystem(macName: { "Mac mini M2 Pro" }, chooseFolder: { [folders] in
                folders.asked += 1
                return folders.answer
            }))
            .preferredColorScheme(dark ? .dark : .light)
        try await Views.show(view, size: size) { window in
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            await Views.expectSoon { controller.isOpen && Views.terminals(in: window).count == (inTmux ? 2 : 0) }
            await controller.settle()
            try await body(window, controller, grid)
        }
    }

    private static func usage(_ name: String, _ percent: Double, resetsIn minutes: Double) -> AccountUsage {
        AccountUsage(name: name, windows: [UsageWindow(kind: .fiveHour, usedPercent: percent, resetsAt: fixedNow.addingTimeInterval(minutes * 60))])
    }

    /// Opens the card as ⌘N does, with the keyboard in its search and everything read.
    @discardableResult
    func open(_ grid: ControlRoomGridController, in window: NSWindow) async throws -> NewChatModel {
        try #require(grid.openNewChat())
        let model = try #require(Self.model(grid))
        await Views.expectSoon("the search did not take the keyboard") { Self.searchHasKeyboard(in: window) }
        await model.settle()
        // Drawn with what was read.
        await ControlRoomHosting.poll(timeout: .milliseconds(100)) { false }
        return model
    }

    private static func model(_ grid: ControlRoomGridController) -> NewChatModel? {
        guard case let .newChat(model) = grid.dialogs.open else { return nil }
        return model
    }

    // Shared with the limit card's and the branch list's tests.

    /// The card's choice whose name starts with `name`.
    static func stop(_ name: String, in window: NSWindow) -> ControlRoomCardStop.Stop? {
        window.contentView.flatMap { content in
            Views.views(ControlRoomCardStop.Stop.self, in: content).first { $0.accessibilityLabel()?.hasPrefix(name) == true }
        }
    }

    /// VoiceOver's press.
    static func press(_ name: String, in window: NSWindow) throws {
        #expect(try #require(stop(name, in: window)).accessibilityPerformPress())
    }

    static func field(_ label: String, in window: NSWindow) -> ControlRoomPlainLineField.Field? {
        window.contentView.flatMap { content in
            Views.views(ControlRoomPlainLineField.Field.self, in: content).first { $0.accessibilityLabel() == label }
        }
    }

    private static func search(in window: NSWindow) -> ControlRoomPlainLineField.Field? {
        field(ControlRoomText.newChatFind, in: window)
    }

    static func branchField(in window: NSWindow) -> ControlRoomPlainLineField.Field? {
        field(ControlRoomText.newChatBranchName, in: window)
    }

    static func message(in window: NSWindow) -> ControlRoomCardMessage.Field? {
        window.contentView.flatMap { Views.views(ControlRoomCardMessage.Field.self, in: $0).first }
    }

    static func searchHasKeyboard(in window: NSWindow) -> Bool {
        search(in: window)?.currentEditor().map { $0 === window.firstResponder } ?? false
    }

    /// The scroll view of the project rows: the one inside the card's own.
    private static func projectRows(in window: NSWindow) -> NSScrollView? {
        guard let content = window.contentView else { return nil }
        return Views.views(NSScrollView.self, in: content).first {
            ControlRoomCardKeyboard.Holder.isInCard($0, of: window) && $0.enclosingScrollView != nil && !($0.documentView is NSTextView)
        }
    }

    // MARK: Keys as they are pressed

    static func commandN(in window: NSWindow) {
        Views.press("n", characters: "n", modifiers: .command, keyCode: UInt16(kVK_ANSI_N), in: window)
    }

    static func type(_ character: Character, in window: NSWindow) {
        // The text system types the character; the key matters only to the window's own keys, none of which are plain.
        Views.press(String(character), characters: String(character), modifiers: [], keyCode: UInt16(character == " " ? kVK_Space : kVK_ANSI_A), in: window)
    }

    static func tab(_ modifiers: NSEvent.ModifierFlags = [], in window: NSWindow) {
        let typed = modifiers.contains(.shift) ? "\u{19}" : "\t"
        Views.press(typed, characters: typed, modifiers: modifiers, keyCode: UInt16(kVK_Tab), in: window)
    }

    static func `return`(in window: NSWindow) {
        Views.press("\r", characters: "\r", modifiers: [], keyCode: UInt16(kVK_Return), in: window)
    }

    static func commandReturn(in window: NSWindow) {
        Views.press("\r", characters: "\r", modifiers: .command, keyCode: UInt16(kVK_Return), in: window)
    }

    static func escape(in window: NSWindow) {
        Views.press("\u{1b}", characters: "\u{1b}", modifiers: [], keyCode: UInt16(kVK_Escape), in: window)
    }

    static func arrow(_ key: ControlRoomHosting.Key, in window: NSWindow) {
        let (character, code) = key == .up ? (NSUpArrowFunctionKey, kVK_UpArrow) : (NSDownArrowFunctionKey, kVK_DownArrow)
        let typed = String(UnicodeScalar(character)!)
        Views.press(typed, characters: typed, modifiers: [.function, .numericPad], keyCode: UInt16(code), in: window)
    }

    // MARK: What is drawn

    /// A line of text the window draws, in the content view's points.
    struct Line {
        let text: String
        let frame: CGRect

        /// Whether it has `text`, letters and digits only: the recognizer takes "·" and "⌘" for others.
        func shows(_ text: String) -> Bool {
            Self.plain(self.text).contains(Self.plain(text))
        }

        private static func plain(_ text: String) -> String {
            text.lowercased().filter { $0.isLetter || $0.isNumber }
        }
    }

    static func lines(inTheCardOf window: NSWindow) throws -> [Line] {
        let card: CGRect = try #require(Views.shownCardFrame(in: window))
        return try lines(in: window, area: card)
    }

    /// The lines of the card (`inPieces`: `lines(inPiecesOfTheCardOf:)`) once one shows `text`, else those read last.
    static func lines(inTheCardOf window: NSWindow, inPieces: Bool = false, untilOneShows text: String) async -> [Line] {
        var lines: [Line] = []
        _ = await ControlRoomHosting.poll {
            lines = (try? inPieces ? Self.lines(inPiecesOfTheCardOf: window) : Self.lines(inTheCardOf: window)) ?? []
            return lines.contains { $0.shows(text) }
        }
        return lines
    }

    /// The lines of the card whole and in pieces, some more than once: the recognizer passes over a line in one cut of a
    /// card with an error and reads it in another.
    static func lines(inPiecesOfTheCardOf window: NSWindow) throws -> [Line] {
        let card = try #require(Views.shownCardFrame(in: window))
        let left = card.divided(atDistance: card.width / 2, from: .minXEdge).slice
        let areas = [card, card.divided(atDistance: card.height / 3, from: .maxYEdge).slice,
                     left, left.divided(atDistance: card.height / 2, from: .maxYEdge).slice]
        return try areas.flatMap { try lines(in: window, area: $0) }
    }

    /// The lines of text drawn in `area` of the window, top to bottom.
    static func lines(in window: NSWindow, area: CGRect? = nil) throws -> [Line] {
        let content = try #require(window.contentView)
        let area = (area ?? content.bounds).intersection(content.bounds)
        let image = try #require(try ControlRoomComposerViewTests.snapshot(window).cgImage)
        // The window's background is not in the snapshot: without one, text on it is dark on nothing.
        return try lines(in: image, of: content, area: area, over: ControlRoomPaneMetrics.isDark(window.effectiveAppearance) ? .black : .white)
    }

    /// The same of a picture of `content`, laid over a color.
    static func lines(in image: CGImage, of content: NSView, area: CGRect, over background: CGColor) throws -> [Line] {
        let scale = CGFloat(image.width) / content.bounds.width
        let part = try #require(image.cropping(to: area.applying(CGAffineTransform(scaleX: scale, y: scale))))
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        let context = try #require(CGContext(
            data: nil, width: part.width, height: part.height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        let whole = CGRect(x: 0, y: 0, width: part.width, height: part.height)
        context.setFillColor(background)
        context.fill(whole)
        context.draw(part, in: whole)
        try VNImageRequestHandler(cgImage: try #require(context.makeImage())).perform([request])
        return (request.results ?? []).compactMap { result -> Line? in
            guard let text = result.topCandidates(1).first?.string else { return nil }
            let box = result.boundingBox
            return Line(text: text, frame: CGRect(
                x: area.minX + box.minX * area.width, y: area.minY + (1 - box.maxY) * area.height,
                width: box.width * area.width, height: box.height * area.height
            ))
        }
        .sorted { $0.frame.minY < $1.frame.minY }
    }

    /// The window's content as drawn, read in sRGB, 0–255.
    struct Pixels {
        let pixels: ControlRoomPixels

        @MainActor init(_ window: NSWindow, dark: Bool) throws {
            pixels = try ControlRoomMarkdownViewTests.pixels(of: try #require(window.contentView), dark: dark)
        }

        @MainActor func color(at point: CGPoint) -> (red: Int, green: Int, blue: Int) {
            let color = pixels.color(at: point)
            return (Int((color.red * 255).rounded()), Int((color.green * 255).rounded()), Int((color.blue * 255).rounded()))
        }

        @MainActor func isNear(_ expected: (Int, Int, Int), at point: CGPoint) -> Bool {
            let found = color(at: point)
            return max(abs(found.red - expected.0), abs(found.green - expected.1), abs(found.blue - expected.2)) <= 4
        }
    }
}

extension NSView {
    /// Its frame in its window's content view.
    var frameInContent: CGRect {
        window?.contentView.map { convert(bounds, to: $0) } ?? .zero
    }
}

extension CGRect {
    var center: CGPoint { CGPoint(x: midX, y: midY) }
}
