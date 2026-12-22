import AppKit
import SwiftUI
import Testing
@testable import Workdeck

/// The New chat card's list of branches (past chats spec §5, artboard 0N): its rows, then its keys, its clicks and its
/// place over the card in Control Room's window, as `ControlRoomNewChatCardTests` shows it. One test at a time, as there.
@MainActor
@Suite(.serialized)
struct ControlRoomBranchListTests {
    private typealias Views = ControlRoomGridViewsTests
    private typealias Card = ControlRoomNewChatCardTests
    private typealias Row = BranchListRows.Row
    private let card = Card()

    // MARK: Its rows

    private static let hour: TimeInterval = 3600

    private static func branch(_ name: String, hoursAgo: Double, worktree: String? = nil, isMissing: Bool = false) -> GitBranch {
        GitBranch(name: name, committedAt: fixedNow.addingTimeInterval(-hoursAgo * hour), worktree: worktree.map { URL(filePath: $0) },
                  isWorktreeMissing: isMissing)
    }

    /// Newest commit first, as git lists them.
    private static let branches = [
        branch("develop", hoursAgo: 0.5), branch("fix/limit-alerts", hoursAgo: 24, worktree: "/p/alerts"),
        branch("feature/cli", hoursAgo: 48, worktree: "/p/Workdeck"), branch("Main", hoursAgo: 24 * 9),
        branch("old", hoursAgo: 24 * 10, worktree: "/p/gone", isMissing: true),
    ]

    private static func rows(_ kind: BranchListRows.Kind, current: String? = "feature/cli", picked: String? = nil, query: String = "") -> [Row] {
        BranchListRows.rows(branches, current: current, kind: kind, picked: picked, query: query, now: fixedNow)
    }

    @Test func theCurrentBranchIsFirstAndNotOffered() {
        let rows = Self.rows(.pick)
        #expect(rows.map(\.name) == ["New branch", "feature/cli", "develop", "fix/limit-alerts", "Main", "old"])
        #expect(rows[0].isOffered && rows[0].isPicked && rows[0].branch == nil && rows[0].note.isEmpty)
        #expect(!rows[1].isOffered && !rows[1].isPicked && rows[1].note == "open in the project folder")
        let picked = Self.rows(.pick, picked: "develop")
        #expect(picked.filter(\.isPicked).map(\.name) == ["develop"])
        // Off a branch no branch is taken by the folder.
        #expect(Self.rows(.pick, current: nil).map(\.name) == ["New branch", "develop", "fix/limit-alerts", "feature/cli", "Main", "old"])
    }

    @Test func notesNameTheWorktreeAndTheAge() {
        let notes = Dictionary(uniqueKeysWithValues: Self.rows(.pick).map { ($0.name, $0.note) })
        let nineDays = ControlRoomText.age(fixedNow.addingTimeInterval(-24 * 9 * Self.hour), now: fixedNow)
        #expect(notes["develop"] == "30 min" && notes["fix/limit-alerts"] == "has a worktree · yesterday" && notes["Main"] == nineDays)
    }

    @Test func aMissingWorktreeIsNotOffered() throws {
        let old = try #require(Self.rows(.pick).last)
        #expect(!old.isOffered && old.note == "its worktree is missing")
        // A new branch can start from it all the same.
        let base = try #require(Self.rows(.base).last)
        #expect(base.name == "old" && base.isOffered && base.note != old.note)
    }

    /// The project is itself a worktree of a repository whose main folder has the branch open.
    @Test func theMainFoldersBranchIsNotOffered() throws {
        let branches = [
            Self.branch("develop", hoursAgo: 0.5),
            GitBranch(name: "main", committedAt: fixedNow, worktree: URL(filePath: "/p/Workdeck"), isWorktreeMissing: false, isInMainFolder: true),
        ]
        func row(_ kind: BranchListRows.Kind, current: String) throws -> Row {
            try #require(BranchListRows.rows(branches, current: current, kind: kind, picked: nil, query: "", now: fixedNow).first { $0.name == "main" })
        }
        let main = try row(.pick, current: "review")
        #expect(!main.isOffered && main.note == "open in the repository's main folder")
        #expect(try row(.pick, current: "main").note == "open in the project folder")
        #expect(try row(.base, current: "review").isOffered && row(.base, current: "review").note == "now")
    }

    @Test func theBaseListOffersTheCurrentBranch() {
        let rows = Self.rows(.base)
        #expect(rows.map(\.name) == ["feature/cli", "develop", "fix/limit-alerts", "Main", "old"])
        #expect(rows[0].note == "current" && rows[0].branch == "feature/cli" && rows.allSatisfy(\.isOffered))
        // Without a commit the branch is not there yet.
        #expect(BranchListRows.rows([], current: "main", kind: .base, picked: nil, query: "", now: fixedNow).map(\.branch) == [nil])
        #expect(rows.filter(\.isPicked).map(\.name) == ["feature/cli"] && rows[2].note == "yesterday")
        #expect(Self.rows(.base, picked: "Main").filter(\.isPicked).map(\.name) == ["Main"])
        #expect(Self.rows(.base, picked: "feature/cli").filter(\.isPicked).map(\.name) == ["feature/cli"])
        // Off a branch the way back to the folder's commit stays.
        let detached = Self.rows(.base, current: nil)
        #expect(detached.count == 6 && detached[0].name == "detached HEAD" && detached[0].note == "current" && detached[0].branch == nil)
    }

    @Test func typingNarrowsAndLeavesNewBranchOut() {
        #expect(Self.rows(.pick, query: " LI ").map(\.name) == ["feature/cli", "fix/limit-alerts"])
        #expect(Self.rows(.pick, query: "main").map(\.name) == ["Main"])
        #expect(Self.rows(.pick, query: "new").isEmpty && Self.rows(.pick, query: "  ").count == 6)
        #expect(Self.rows(.base, query: "e").map(\.name) == ["feature/cli", "develop", "fix/limit-alerts"])
    }

    @Test func arrowsPassWhatIsNotOffered() {
        let rows = Self.rows(.pick)
        #expect(BranchListRows.start(in: rows, query: "") == "New branch")
        #expect(BranchListRows.step(from: "New branch", by: 1, in: rows) == "develop")
        #expect(BranchListRows.step(from: "develop", by: -1, in: rows) == "New branch")
        #expect(BranchListRows.step(from: "New branch", by: -1, in: rows) == "New branch")
        // The last one has no worktree to work in.
        #expect(BranchListRows.step(from: "Main", by: 1, in: rows) == "Main")
        // A search starts at its first match, unless it is a branch's whole name.
        #expect(BranchListRows.start(in: Self.rows(.pick, query: "li"), query: "li") == "fix/limit-alerts")
        let mains = BranchListRows.rows(
            [GitBranch(name: "fix/main-menu"), GitBranch(name: "main")], current: nil, kind: .pick, picked: nil, query: "Main ", now: fixedNow
        )
        #expect(BranchListRows.start(in: mains, query: "Main ") == "main")
        // Nothing there can be picked.
        let none = Self.rows(.pick, query: "cli")
        #expect(none.count == 1 && BranchListRows.start(in: none, query: "cli") == nil && BranchListRows.step(from: nil, by: 1, in: none) == nil)
    }

    @Test func rowsLeaveNamesOutOfDescriptions() {
        for row in Self.rows(.pick) {
            var dumped = ""
            dump(row, to: &dumped)
            #expect(!"\(row)\(String(reflecting: row))\(dumped)".contains(row.name))
        }
    }

    // MARK: Its keys

    @Test func returnPicksAndGivesTheKeyboardBack() async throws {
        try await showRow { window, _, model in
            try await openList(.pick, in: window)
            Card.arrow(.down, in: window)
            Card.return(in: window)
            await expectClosed(in: window, keyboardOn: "Branch, develop")
            #expect(model.branchPick == .existing("develop") && Card.branchField(in: window) == nil)

            // It opens on what is picked; typed, it picks the first match.
            try await openList(.pick, in: window)
            Card.arrow(.down, in: window)
            for key in "LIM" { Card.type(key, in: window) }
            await Views.expectSoon { Self.search(in: window)?.stringValue == "LIM" }
            Card.return(in: window)
            await expectClosed(in: window, keyboardOn: "Branch, fix/limit-alerts")

            // Nothing matches: the list stays, and so does the pick.
            try await openList(.pick, in: window)
            for key in "zz" { Card.type(key, in: window) }
            await Views.expectSoon { Self.search(in: window)?.stringValue == "zz" }
            await ControlRoomHosting.poll(timeout: .milliseconds(100)) { false }
            #expect(try Card.lines(in: window, area: Self.listFrame(in: window)).contains { $0.shows("No branch matches") })
            Card.return(in: window)
            #expect(Self.listFrame(in: window) != nil && model.branchPick == .existing("fix/limit-alerts"))
            Card.escape(in: window)
            await expectClosed(in: window, keyboardOn: "Branch, fix/limit-alerts")

            // The way back to a new one, then where it starts.
            try await openList(.pick, in: window)
            for _ in 0..<5 { Card.arrow(.up, in: window) }
            Card.return(in: window)
            await expectClosed(in: window, keyboardOn: "Branch, New branch")
            #expect(model.branchPick == .new && Card.branchField(in: window) != nil)
            try await openList(.base, in: window)
            Card.arrow(.down, in: window)
            Card.return(in: window)
            await expectClosed(in: window, keyboardOn: "Where the new branch starts, develop")
            #expect(model.baseBranch == "develop" && model.branchNote?.text == "Starts from develop's last commit.")
            try await openList(.base, in: window)
            Card.arrow(.up, in: window)
            Card.return(in: window)
            await expectClosed(in: window, keyboardOn: "Where the new branch starts, main")
            #expect(model.baseBranch == "main" && card.chat.starter.requests.isEmpty)
        }
    }

    @Test func escClosesTheListOnly() async throws {
        try await showRow { window, grid, model in
            for kind in [BranchListRows.Kind.pick, .base] {
                try await openList(kind, in: window)
                Card.arrow(.down, in: window)
                Card.escape(in: window)
                await expectClosed(in: window, keyboardOn: kind == .pick ? "Branch, New branch" : "Where the new branch starts, main")
                #expect(grid.dialogs.open != nil && model.branchPick == .new && model.baseBranch == nil)
            }
            Card.escape(in: window)
            #expect(grid.dialogs.open == nil)
        }
    }

    /// The keys right after the one that opened it, before its search has the keyboard: they are the list's, not the card's.
    @Test func itsKeysAreItsOwnFromTheStart() async throws {
        try await showRow { window, grid, model in
            window.makeFirstResponder(Card.stop("Branch", in: window))
            Card.type(" ", in: window)
            await ControlRoomHosting.poll { Self.listFrame(in: window) != nil }
            // On a busy Mac the search can have it by now, and takes it only once.
            if !Self.hasKeyboard(in: window) { window.makeFirstResponder(Card.message(in: window)) }
            Card.type("x", in: window)
            Card.return(in: window)
            #expect(!model.isStarting && model.message.isEmpty && card.chat.starter.requests.isEmpty)
            await Views.expectSoon("the list has no keyboard") { Self.hasKeyboard(in: window) }
            // Tab reaches nothing under it.
            Card.tab(in: window)
            Card.tab(.shift, in: window)
            #expect(Self.hasKeyboard(in: window) && grid.dialogs.open != nil)
        }
    }

    /// ⌘↩ is Return to the list: a chat on another branch than the one ↑↓ are on would surprise. The next one starts, not
    /// the same one held on.
    @Test func commandReturnPicksAndTheNextOneStarts() async throws {
        try await showRow { window, grid, model in
            card.chat.starter.results = [.failure(.tmuxMissing)]
            try await openList(.pick, in: window)
            Card.arrow(.down, in: window)
            Card.commandReturn(in: window)
            await expectClosed(in: window, keyboardOn: "Branch, develop")
            Views.press("\r", characters: "\r", modifiers: .command, keyCode: 36, isARepeat: true, in: window)
            #expect(model.branchPick == .existing("develop") && !model.isStarting && card.chat.starter.requests.isEmpty)
            Card.commandReturn(in: window)
            await Views.expectSoon { model.error != nil }
            #expect(card.chat.starter.requests.map(\.worktree) == [.existing(branch: "develop")])
            await Views.expectSoon("the button has no keyboard") {
                (window.firstResponder as? ControlRoomCardStop.Stop)?.accessibilityLabel() == "Branch, develop"
            }
            // With nothing to pick it does nothing, as Return.
            try await openList(.pick, in: window)
            for key in "zz" { Card.type(key, in: window) }
            await Views.expectSoon { Self.search(in: window)?.stringValue == "zz" }
            Card.commandReturn(in: window)
            await ControlRoomHosting.poll(timeout: .milliseconds(100)) { false }
            #expect(Self.listFrame(in: window) != nil && card.chat.starter.requests.count == 1)
            Card.escape(in: window)
            await expectClosed(in: window, keyboardOn: "Branch, develop")
            Card.commandReturn(in: window)
            await Views.expectSoon { grid.dialogs.open == nil }
        }
    }

    // MARK: Its clicks

    @Test func aClickPicks() async throws {
        try await showRow { window, _, model in
            try await openList(.pick, in: window)
            // The one that is open in the folder picks nothing, nor does what is beside the rows.
            let lines = try Card.lines(in: window, area: Self.listFrame(in: window))
            for text in ["open in the project folder", "BRANCHES YOU HAVE"] {
                Views.click(at: try #require(lines.first { $0.shows(text) }, "\(lines.map(\.text))").frame.center, in: window)
            }
            await ControlRoomHosting.poll(timeout: .milliseconds(200)) { false }
            #expect(Self.hasKeyboard(in: window) && model.branchPick == .new)
            Views.click(at: try #require(lines.first { $0.shows("develop") }).frame.center, in: window)
            await expectClosed(in: window, keyboardOn: "Branch, develop")
            #expect(model.branchPick == .existing("develop"))
        }
    }

    /// On a project, on Cancel, on the dim beside the card and on the chat list's: none of them gets the click.
    @Test func aClickElsewhereClosesTheListOnly() async throws {
        // So many that the list opens over its row, clear of the buttons.
        try await showRow(branches: (0..<20).map { Self.branch("feature/number-\($0)", hoursAgo: Double($0)) }) { window, grid, model in
            let frame = try #require(Views.shownCardFrame(in: window))
            let lines = try Card.lines(inTheCardOf: window)
            let (project, cancel) = (try #require(lines.first { $0.shows("api-server") }), try #require(lines.first { $0.shows("Cancel") }))
            let dim = CGPoint(x: frame.maxX + 12, y: frame.midY)
            for point in [project.frame.center, cancel.frame.center, dim, CGPoint(x: 40, y: frame.midY)] {
                try await openList(.pick, in: window)
                try #require(Self.listFrame(in: window)?.contains(point) == false, "\(point) is on the list")
                Views.click(at: point, in: window)
                await expectClosed(in: window, keyboardOn: "Branch, New branch")
                #expect(grid.dialogs.open != nil && model.project?.name == "Workdeck", "a click at \(point) went through")
            }
            // A typed message keeps the card open, not the list.
            model.message = "a"
            for point in [dim, CGPoint(x: 40, y: frame.midY)] {
                try await openList(.base, in: window)
                Views.click(at: point, in: window)
                await expectClosed(in: window, keyboardOn: "Where the new branch starts, main")
                #expect(grid.dialogs.open != nil)
            }
        }
    }

    /// One list at a time, over the row it belongs to; it goes with that row.
    @Test func theListGoesWithItsRow() async throws {
        try await showRow { window, grid, model in
            try await openList(.pick, in: window)
            let covers = { window.contentView.map { Views.views(ControlRoomCardCover.Cover.self, in: $0).count } }
            try Card.press("Where the new branch starts", in: window)
            await ControlRoomHosting.poll(timeout: .milliseconds(200)) { false }
            #expect(covers() == 1)
            model.place = .folder
            await Views.expectSoon { Self.listFrame(in: window) == nil }
            model.place = .worktree
            await ControlRoomHosting.poll(timeout: .milliseconds(200)) { false }
            #expect(Self.listFrame(in: window) == nil, "it came back by itself")

            // Its button goes with the new branch.
            try await openList(.base, in: window)
            model.branchPick = .existing("develop")
            await Views.expectSoon("the list lost its button") { Self.listFrame(in: window) == nil }
            model.branchPick = .new
            await ControlRoomHosting.poll(timeout: .milliseconds(200)) { false }

            // While git is asked about the next project the last one's row still shows, and opens nothing.
            try await openList(.base, in: window)
            let gate = TestGate()
            card.chat.git.stateGate = { _ in await gate.wait() }
            model.pick(try #require(model.projects.last))
            await Views.expectSoon { Self.listFrame(in: window) == nil }
            #expect(!model.isCheckoutKnown)
            try Card.press("Branch", in: window)
            await ControlRoomHosting.poll(timeout: .milliseconds(200)) { false }
            #expect(Self.listFrame(in: window) == nil, "it opened on the last project's row")
            gate.open()
            await Views.expectSoon { Card.stop("Branch", in: window) == nil }
            #expect(Self.listFrame(in: window) == nil)
            model.place = .worktree
            await Views.expectSoon { Card.stop("Branch", in: window) != nil }
            await model.settle()
            await ControlRoomHosting.poll(timeout: .milliseconds(200)) { false }
            try await openList(.pick, in: window)
            grid.dialogs.close()
            await Views.expectSoon { Self.listFrame(in: window) == nil }
            #expect(grid.openNewChat())
            await Views.expectSoon { Card.searchHasKeyboard(in: window) }
            #expect(Self.listFrame(in: window) == nil)
        }
    }

    // MARK: What it lists

    /// 600 branches: at most 8 are shown, the picked one among them; it narrows as fast as one types.
    @Test func hundredsOfBranchesOpenAndNarrowAtOnce() async throws {
        let many = (0..<600).map { Self.branch("feature/number-\($0)", hoursAgo: Double($0) * 7, worktree: $0 % 9 == 0 ? "/p/\($0)" : nil) }
        let clock = ContinuousClock()
        let time = clock.measure {
            for _ in 0..<10 { _ = BranchListRows.rows(many, current: "main", kind: .pick, picked: nil, query: "", now: fixedNow) }
        }
        #expect(time < .milliseconds(200), "\(time) for ten listings")
        try await showRow(branches: many) { window, _, model in
            model.branchPick = .existing("feature/number-300")
            try await openList(.pick, in: window)
            await ControlRoomHosting.poll(timeout: .milliseconds(200)) { false }
            let frame = try #require(Self.listFrame(in: window))
            let lines = try Card.lines(in: window, area: frame)
            #expect(lines.contains { $0.shows("number-300") }, "\(lines.map(\.text))")
            #expect((7...9).contains(lines.count { $0.shows("feature/number") }), "\(lines.map(\.text))")
            for key in "599" { Card.type(key, in: window) }
            await Views.expectSoon { Self.search(in: window)?.stringValue == "599" }
            await ControlRoomHosting.poll(timeout: .milliseconds(100)) { false }
            #expect(Self.listFrame(in: window) == frame, "the search moved the list")
            Card.return(in: window)
            await expectClosed(in: window, keyboardOn: "Branch, feature/number-599")
        }
    }

    /// Opened before git told of any: New branch and the folder's own, with room for those that come.
    @Test func branchesComeIntoAnOpenList() async throws {
        let gate = TestGate()
        card.chat.git.branchesGate = { _ in await gate.wait() }
        try await showRow(isRead: false) { window, _, model in
            try await openList(.pick, in: window)
            await ControlRoomHosting.poll(timeout: .milliseconds(100)) { false }
            let frame = try #require(Self.listFrame(in: window))
            var lines = try Card.lines(in: window, area: frame)
            #expect(lines.contains { $0.shows("New branch") } && lines.contains { $0.shows("open in the project folder") }, "\(lines.map(\.text))")
            #expect(!lines.contains { $0.shows("could not read") })
            gate.open()
            await model.settle()
            await ControlRoomHosting.poll(timeout: .milliseconds(100)) { false }
            lines = try Card.lines(in: window, area: frame)
            #expect(lines.contains { $0.shows("develop") } && Self.listFrame(in: window) == frame, "\(lines.map(\.text))")
        }
    }

    /// Git is asked again as the list opens. What it tells then would move the rows under the pointer: it shows the next
    /// time.
    @Test func theRowsOfAnOpenListStay() async throws {
        try await showRow { window, _, model in
            card.chat.git.branchList = ["hotfix", "fix/limit-alerts"].map { GitBranch(name: $0) }
            card.chat.checkOut(card.chat.live[0], branch: "hotfix")
            for (kind, first) in [(BranchListRows.Kind.pick, "New branch"), (.base, "hotfix")] {
                try await openList(kind, in: window)
                await model.settle()
                await ControlRoomHosting.poll(timeout: .milliseconds(200)) { false }
                #expect(model.branches.map(\.name) == ["hotfix", "fix/limit-alerts"] && model.currentBranch == "hotfix")
                let lines = try Card.lines(in: window, area: Self.listFrame(in: window))
                #expect(lines.contains { $0.shows(first) })
                let names = ["main", "develop", "fix/limit-alerts", "hotfix"].filter { name in lines.contains { $0.shows(name) } }
                #expect(names == (kind == .pick ? ["main", "develop", "fix/limit-alerts"] : ["fix/limit-alerts", "hotfix"]), "\(lines.map(\.text))")
                Card.escape(in: window)
                await Views.expectSoon { Self.listFrame(in: window) == nil }
            }
        }
    }

    @Test func branchesThatCannotBeReadAreSaidToBe() async throws {
        try await showRow(branches: nil) { window, _, model in
            for (kind, first) in [(BranchListRows.Kind.pick, "New branch"), (.base, "main")] {
                try await openList(kind, in: window)
                await ControlRoomHosting.poll(timeout: .milliseconds(100)) { false }
                let lines = try Card.lines(in: window, area: Self.listFrame(in: window))
                #expect(lines.contains { $0.shows(first) } && lines.contains { $0.shows("Workdeck could not read the branches.") }, "\(lines.map(\.text))")
                #expect(!lines.contains { $0.shows("open in the project folder") })
                Card.return(in: window)
                await Views.expectSoon { Self.listFrame(in: window) == nil }
            }
            #expect(model.branchPick == .new && model.baseBranch == nil)
        }
    }

    // MARK: Its place

    /// Under the row where it fits, else where there is more room, and never out of the area.
    @Test func theListOpensWhereItFits() {
        let area = CGRect(x: 0, y: 0, width: 700, height: 560)
        func frame(_ height: CGFloat, rowAt y: CGFloat) -> CGRect {
            ControlRoomCardOverPlacement.frame(height: height, row: CGRect(x: 42, y: y, width: 616, height: 30), in: area)
        }
        #expect(frame(200, rowAt: 300) == CGRect(x: 42, y: 335, width: 616, height: 200))
        #expect(frame(250, rowAt: 300) == CGRect(x: 42, y: 45, width: 616, height: 250))
        #expect(frame(400, rowAt: 300) == CGRect(x: 42, y: 8, width: 616, height: 287))
        #expect(frame(400, rowAt: 200) == CGRect(x: 42, y: 235, width: 616, height: 317))
        // Past the card's fold, where VoiceOver can press it.
        #expect(frame(250, rowAt: 700) == CGRect(x: 42, y: 302, width: 616, height: 250))
    }

    /// The narrow window the card scrolls in, and one with room.
    @Test func theListStaysInsideTheWindow() async throws {
        let many = (0..<20).map { Self.branch("feature/number-\($0)", hoursAgo: Double($0)) }
        for (size, isUnder) in [(CGSize(width: 700, height: 560), nil), (CGSize(width: 1000, height: 1100), true)] as [(CGSize, Bool?)] {
            try await showCard(size, branches: many) { window, model in
                for kind in [BranchListRows.Kind.pick, .base] {
                    try await openList(kind, in: window)
                    await ControlRoomHosting.poll(timeout: .milliseconds(100)) { false }
                    let list = try #require(Self.listFrame(in: window))
                    let row = try #require(Card.stop("Branch", in: window)).frameInContent
                    let content = try #require(window.contentView)
                    let area = content.convert(window.contentLayoutRect, from: nil)
                    #expect(area.insetBy(dx: 20, dy: 7).contains(list), "\(list) in \(area)")
                    let (above, under) = (row.minY - 5 - list.maxY, list.minY - row.maxY - 5)
                    #expect(abs(isUnder == true ? under : isUnder == false ? above : min(abs(above), abs(under))) < 1.5, "\(list) at \(row)")
                    // Over it there was more room.
                    #expect((list.minY > row.maxY) == (isUnder ?? (area.maxY - row.maxY > row.minY - area.minY)))
                    #expect(abs(list.minX - row.minX) < 1 && list.height > 150)
                    if isUnder == true { #expect(abs(list.height - (kind == .pick ? 344 : 282)) < 3, "\(list.height)") }
                    model.place = .folder
                    await Views.expectSoon { Self.listFrame(in: window) == nil }
                    model.place = .worktree
                    await Views.expectSoon { Card.stop("Branch", in: window) != nil }
                }
            }
        }
    }

    // MARK: For a look

    /// `WORKDECK_CONTROL_ROOM_RENDER=<folder>`: the card with its lists open and the row's other states, against the
    /// artboards, dark and light.
    @Test(.enabled(if: ControlRoomHosting.renderFolder != nil))
    func renderTheBranchListForALook() async throws {
        let folder = try #require(ControlRoomHosting.renderFolder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let many = (0..<30).map { Self.branch("feature/number-\($0)", hoursAgo: Double($0) * 5) }
        for dark in [true, false] {
            @MainActor func write(_ name: String, _ window: NSWindow) async throws {
                await ControlRoomHosting.poll(timeout: .milliseconds(400)) { false }
                let rep = try ControlRoomComposerViewTests.snapshot(window)
                try #require(rep.representation(using: .png, properties: [:]))
                    .write(to: folder.appending(path: "branches-\(name)-\(dark ? "dark" : "light").png"))
            }
            card.chat.names = [card.chat.root.appending(path: "Workdeck").path: "Docs pass for the CLI"]
            for (size, name) in [(CGSize(width: 1400, height: 900), "full"), (CGSize(width: 1600, height: 1100), "tall")] {
                try await showRow(size, dark: dark, branch: "feature/cli", branches: Self.branches) { window, _, model in
                    model.message = "Build the review screen for /settings, same style as the settings rows."
                    model.branchName = "review-screen"
                    model.place = .folder
                    try await write("\(name)-folder", window)
                    model.place = .worktree
                    try await write("\(name)-new", window)
                    for kind in [BranchListRows.Kind.pick, .base] {
                        try await openList(kind, in: window)
                        try await write("\(name)-open-\(kind)", window)
                        if kind == .pick {
                            Card.arrow(.down, in: window)
                            Card.arrow(.down, in: window)
                            try await write("\(name)-moved", window)
                            for key in "fea" { Card.type(key, in: window) }
                            try await write("\(name)-search", window)
                        }
                        Card.escape(in: window)
                        await Views.expectSoon { Self.listFrame(in: window) == nil }
                    }
                    model.branchPick = .existing("fix/limit-alerts")
                    try await write("\(name)-existing", window)
                    model.branchPick = .new
                    model.branchName = "build-the-review-screen-for-the-settings"
                    model.baseBranch = "feature/build-the-review-screen-for-the-settings"
                    try await write("\(name)-long", window)
                }
            }
            for (branches, name) in [(many, "many"), (Self.branches, "few"), (nil, "unread")] as [([GitBranch]?, String)] {
                try await showCard(CGSize(width: 700, height: 560), dark: dark, branches: branches) { window, model in
                    for kind in [BranchListRows.Kind.pick, .base] {
                        try await openList(kind, in: window)
                        try await write("small-\(name)-\(kind)", window)
                        model.place = .folder
                        await Views.expectSoon { Self.listFrame(in: window) == nil }
                        model.place = .worktree
                        await Views.expectSoon { Card.stop("Branch", in: window) != nil }
                    }
                }
            }
        }
    }

    // MARK: Helpers

    /// Control Room's window with the New chat card open on a worktree, its branches read.
    private func showRow(
        _ size: CGSize = CGSize(width: 1400, height: 900), dark: Bool = true, branch: String = "main",
        branches: [GitBranch]? = ["develop", "fix/limit-alerts", "main"].map { GitBranch(name: $0) }, isRead: Bool = true,
        _ body: (NSWindow, ControlRoomGridController, NewChatModel) async throws -> Void
    ) async throws {
        card.chat.git.branchList = branches
        try await card.showWindow(size, dark: dark) { window, _, grid in
            card.chat.checkOut(card.chat.live[0], branch: branch)
            let model = try await card.open(grid, in: window)
            model.place = .worktree
            if isRead { await model.settle() }
            await Views.expectSoon("no branch row") { Card.stop("Branch", in: window) != nil }
            await ControlRoomHosting.poll(timeout: .milliseconds(100)) { false }
            try await body(window, grid, model)
        }
    }

    /// The card alone in a window of `size`, narrower than Control Room's own: the area it can lie over there.
    private func showCard(
        _ size: CGSize, dark: Bool = true, branches: [GitBranch]?, _ body: (NSWindow, NewChatModel) async throws -> Void
    ) async throws {
        let project = try card.chat.folder("Workdeck", minutesAgo: 1)
        card.chat.live = [project]
        card.chat.checkOut(project, branch: "feature/cli")
        card.chat.git.branchList = branches
        let (model, dialogs) = (await card.chat.model(project: project.path), ControlRoomDialogs())
        model.place = .worktree
        await model.settle()
        dialogs.show(.newChat(model))
        let view = ControlRoomNewChatCard(model: model, dialogs: dialogs)
            .environment(\.controlRoomCardHost, ControlRoomCardHost(onTakeKeyboard: { _ in }))
            .environment(\.controlRoomNewChatSystem, ControlRoomNewChatSystem(macName: { "Mac mini M2 Pro" }, chooseFolder: { nil }))
            .preferredColorScheme(dark ? .dark : .light)
        try await Views.show(view, size: size) { window in
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            await Views.expectSoon { Card.stop("Branch", in: window) != nil && Card.searchHasKeyboard(in: window) }
            try await body(window, model)
        }
    }

    /// Opens a list by its button's Space, scrolled into view as Tab does, and waits for its search to have the keyboard.
    private func openList(_ kind: BranchListRows.Kind, in window: NSWindow) async throws {
        let button = try #require(Card.stop(kind == .pick ? "Branch" : "Where the new branch starts", in: window))
        button.scrollToVisible(button.bounds)
        await ControlRoomHosting.poll(timeout: .milliseconds(50)) { false }
        window.makeFirstResponder(button)
        Card.type(" ", in: window)
        await Views.expectSoon("the list did not open with the keyboard") { Self.hasKeyboard(in: window) }
    }

    private func expectClosed(in window: NSWindow, keyboardOn button: String, sourceLocation: SourceLocation = #_sourceLocation) async {
        await Views.expectSoon("the list is still open", sourceLocation: sourceLocation) { Self.listFrame(in: window) == nil }
        await Views.expectSoon("\(button) has no keyboard", sourceLocation: sourceLocation) {
            (window.firstResponder as? ControlRoomCardStop.Stop)?.accessibilityLabel() == button
        }
    }

    private static func search(in window: NSWindow) -> ControlRoomPlainLineField.Field? {
        Card.field(ControlRoomText.newChatFindBranch, in: window)
    }

    private static func hasKeyboard(in window: NSWindow) -> Bool {
        search(in: window)?.currentEditor().map { $0 === window.firstResponder } ?? false
    }

    /// The open list's frame in the window's content.
    private static func listFrame(in window: NSWindow) -> CGRect? {
        window.contentView.flatMap { Views.views(ControlRoomCardCover.Cover.self, in: $0).first?.frameInContent }
    }
}
