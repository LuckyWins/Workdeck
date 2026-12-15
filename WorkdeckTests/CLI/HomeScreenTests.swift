import Foundation
import Testing
@testable import Workdeck

struct HomeScreenTests {
    private typealias F = InteractiveFixtures

    /// Spec §5.1's mock with the box 64 columns wide (the mock's 62 plus two of padding). The box's names take the
    /// widest name's columns (`codex`, 5), bars are rounded like `workdeck limits` (62 % fills 7 of 12 cells), resets
    /// come from `LimitsText` (`3h 5m`), Live and Recent rows share the marker column, the chat columns are title,
    /// project 12, account 10, age 4, and part 2 has no tmux tag.
    @Test func homeMatchesTheSpecMock() {
        let expected = [
            "╭─ Workdeck · mac-mini ────────────────────────────────────────╮",
            "│ main  5h ███████░░░░░ 62%  ↺ 1h 20m   week 41%               │",
            "│ work  5h █░░░░░░░░░░░ 12%  ↺ 3h 5m    week  8%               │",
            "│ codex                                  week 15%  ↺ Mon 08:00 │",
            "╰──────────────────────────────────────────────────────────────╯",
            "",
            " Live",
            "   ✻ Workdeck      main   working · Edit NotesPanel.swift  ✦2",
            "   ◐ api-server    work   waiting for you",
            "   · landing       codex  idle · 12m",
            "",
            " Recent chats",
            " › Fix due date colors      Workdeck      main        2m",
            "   Release 1.4 checklist    Workdeck      work        1h",
            "   Migrate auth tokens      api-server    main+work   1d    open",
            "   Landing hero copy        site          main        3d",
            "",
            " ↑↓ select · ⏎ open · tab account · / commands · type to filter",
        ]
        #expect(F.home().map(\.plainText) == expected)
        // The box stays 64 wide on any wider terminal; 65 columns leave the last one free.
        #expect(F.home(width: 65).map(\.plainText) == expected)
        #expect(InteractiveModel.lines(F.state(), width: 80, height: 40, now: fixedNow, calendar: F.utc).map(\.plainText) == expected)
    }

    @Test func homeColorsFollowLevels() throws {
        let data = F.data(limits: F.limits(mainFiveHour: 86, workFiveHour: 97))
        let lines = F.home(F.state(data))
        let main = try #require(lines.line(containing: "│ main"))
        #expect(main.role(of: "██████████") == .level(.warning))
        #expect(main.role(of: "86%") == .level(.warning))
        #expect(main.role(of: "░░") == .emptyBar)
        #expect(main.role(of: "41%") == .level(.normal))
        #expect(main.role(of: "↺ 1h 20m") == .dim)
        let work = try #require(lines.line(containing: "│ work"))
        #expect(work.role(of: "████████████") == .level(.critical))
        #expect(work.role(of: "97%") == .level(.critical))
        #expect(work.role(of: " 8%") == nil)
        #expect(work.role(of: "8%") == .level(.normal))

        let waiting = try #require(lines.line(containing: "api-server    work"))
        #expect(waiting.role(of: "◐") == .waiting)
        #expect(waiting.role(of: "waiting for you") == .waiting)
        #expect(waiting.role(of: "api-server") == .secondary)
        let working = try #require(lines.line(containing: "NotesPanel"))
        #expect(working.role(of: "✦2") == .agents)
        #expect(working.role(of: "working") == .working)
        #expect(working.role(of: "Workdeck") == .secondary)
        #expect(try #require(lines.line(containing: "idle · 12m")).role(of: "idle · 12m") == .dim)

        let fix = try #require(lines.line(containing: "Fix due date colors"))
        #expect(fix.role(of: "Workdeck") == .secondary)
        #expect(fix.role(of: "2m") == .dim)
        #expect(fix.role(of: "›") == .selected)
        #expect(fix.role(of: "Fix due date colors") == .bold)
        let migrate = try #require(lines.line(containing: "Migrate auth tokens"))
        #expect(migrate.role(of: "open") == .waiting)
        #expect(migrate.role(of: "Migrate auth tokens") == .plain)
        #expect(lines[0].spans.allSatisfy { $0.role == .accent })
        #expect(main.spans.first?.role == .accent)
        #expect(main.spans.last?.role == .accent)
    }

    @Test func splitAndMissingFolderTags() throws {
        let chats = [
            F.chat("a", "Split chat", project: "Workdeck", age: 60, isSplit: true),
            F.chat("b", "Gone chat", project: "old", age: 120, projectExists: false),
        ]
        let lines = F.home(F.state(F.data(sessions: [], chats: chats)))
        #expect(try #require(lines.line(containing: "Split chat")).role(of: "split") == .split)
        let gone = try #require(lines.line(containing: "Gone chat"))
        #expect(gone.role(of: "no folder") == .dim)
        #expect(gone.role(of: "Gone chat") == .dim)
        // The title column leaves room for the widest tags, so both rows' accounts line up.
        let columns = ["Split chat", "Gone chat"].map { title in
            lines.line(containing: title)!.plainText.range(of: "main")!.lowerBound.utf16Offset(in: lines.line(containing: title)!.plainText)
        }
        #expect(columns[0] == columns[1])
    }

    @Test func accountsKeepTheirColor() throws {
        let lines = F.home()
        #expect(try #require(lines.line(containing: "│ main")).role(of: "main") == .account(0))
        #expect(try #require(lines.line(containing: "│ work")).role(of: "work") == .account(1))
        #expect(try #require(lines.line(containing: "│ codex")).role(of: "codex") == .codex)

        #expect(try #require(lines.line(containing: "NotesPanel")).role(of: "main") == .account(0))
        #expect(try #require(lines.line(containing: "waiting for you")).role(of: "work") == .account(1))
        #expect(try #require(lines.line(containing: "idle · 12m")).role(of: "codex") == .codex)

        #expect(try #require(lines.line(containing: "Fix due date colors")).role(of: "main") == .account(0))
        #expect(try #require(lines.line(containing: "Release 1.4")).role(of: "work") == .account(1))
        let linked = try #require(lines.line(containing: "Migrate auth tokens"))
        let account = linked.spans.drop { $0.text != "main" }.prefix(3)
        #expect(Array(account) == [StyledSpan("main", .account(0)), StyledSpan("+", .dim), StyledSpan("work", .account(1))])
    }

    @Test func hintKeysAreBright() throws {
        let hint = try #require(F.home().last)
        #expect(hint.spans == [
            StyledSpan(" "),
            StyledSpan("↑↓", .key), StyledSpan(" select", .dim), StyledSpan(" · ", .dim),
            StyledSpan("⏎", .key), StyledSpan(" open", .dim), StyledSpan(" · ", .dim),
            StyledSpan("tab", .key), StyledSpan(" account", .dim), StyledSpan(" · ", .dim),
            StyledSpan("/", .key), StyledSpan(" commands", .dim), StyledSpan(" · ", .dim),
            StyledSpan("type to filter", .dim),
        ])
    }

    @Test func staleAndMissingLimits() throws {
        // The snapshot is three hours old and its 5-hour window has ended since: older than the window it describes.
        let limits = [
            CLILimitsBlock(name: "main", age: 3 * 3600, windows: [
                UsageWindow(kind: .sevenDay, usedPercent: 41, resetsAt: F.thursdayNine),
            ], isOutdated: true),
            CLILimitsBlock(name: "work", age: nil, windows: nil),
            CLILimitsBlock(name: CLILimits.codexName, age: 60, windows: [
                UsageWindow(kind: .sevenDay, usedPercent: 15, resetsAt: F.mondayEight),
            ], kinds: [.sevenDay]),
        ]
        let lines = F.home(F.state(F.data(limits: limits)))
        let main = try #require(lines.line(containing: "│ main"))
        #expect(main.plainText == "│ main  5h ░░░░░░░░░░░░  –              week 41% · 3h ago      │")
        #expect(main.role(of: "41%") == .dim)
        #expect(main.role(of: " · 3h ago") == .dim)
        #expect(main.role(of: "–") == .dim)
        #expect(main.role(of: "░░░░░░░░░░░░") == .emptyBar)
        #expect(!main.spans.contains { if case .level = $0.role { true } else { false } })

        let work = try #require(lines.line(containing: "│ work"))
        #expect(work.plainText == "│ work  no data yet                                            │")
        #expect(work.role(of: "no data yet") == .dim)

        let codex = try #require(lines.line(containing: "│ codex"))
        #expect(!codex.plainText.contains("5h"))
        #expect(codex.plainText.contains("week 15%  ↺ Mon 08:00"))
    }

    @Test func windowThatIsNotRunningShowsADash() throws {
        let limits = [CLILimitsBlock(name: "main", age: 60, windows: [
            UsageWindow(kind: .sevenDay, usedPercent: 41, resetsAt: F.thursdayNine),
        ])]
        let main = try #require(F.home(F.state(F.data(limits: limits))).line(containing: "│ main"))
        #expect(main.plainText == "│ main  5h ░░░░░░░░░░░░  –              week 41%               │")
        #expect(main.role(of: "41%") == .level(.normal))
    }

    @Test func percentKeepsASpaceBeforeIt() throws {
        let percent = { (value: Double?) in
            ScreenParts.percent(value.map { window(.fiveHour, $0) }, level: .normal).map(\.text).joined()
        }
        #expect(percent(62) == " 62%")
        #expect(percent(8) == "  8%")
        #expect(percent(100) == " 100%")
        #expect(percent(nil) == "  – ")

        let limits = [CLILimitsBlock(name: "main", age: 60, windows: [
            window(.fiveHour, 100, resetsIn: 80 * 60),
            UsageWindow(kind: .sevenDay, usedPercent: 100, resetsAt: F.thursdayNine),
        ])] + Array(F.limits().dropFirst())
        let lines = F.home(F.state(F.data(limits: limits)))
        let main = try #require(lines.line(containing: "│ main"))
        #expect(main.plainText == "│ main  5h ████████████ 100%  ↺ 1h 20m   week 100%             │")
        #expect(main.role(of: "100%") == .level(.critical))
        #expect(lines.prefix(5).allSatisfy { CLIText.displayWidth($0.plainText) == 64 })
    }

    @Test func nameColumnFitsTheWidestName() throws {
        var data = F.data()
        data.instances = [F.instances[0], ClaudeInstance.extra(named: "personal", home: F.home)]
        data.limits = [
            CLILimitsBlock(name: "main", age: 120, windows: F.limits()[0].windows),
            CLILimitsBlock(name: "personal", age: 120, windows: F.limits()[0].windows),
        ]
        var lines = F.home(F.state(data))
        #expect(lines.line(containing: "│ main")?.plainText == "│ main     5h ███████░░░░░ 62%  ↺ 1h 20m   week 41%            │")
        let personal = try #require(lines.line(containing: "│ personal"))
        #expect(personal.plainText == "│ personal 5h ███████░░░░░ 62%  ↺ 1h 20m   week 41%            │")
        #expect(personal.role(of: "personal") == .account(1))

        // At most 12 columns: a longer name ends in `…`.
        data.limits[1].name = "a-very-long-name"
        lines = F.home(F.state(data))
        #expect(lines.line(containing: "│ a-very-long…") != nil)
        #expect(lines.line(containing: "│ main         5h") != nil)
        #expect(lines.prefix(4).allSatisfy { CLIText.displayWidth($0.plainText) == 64 })
    }

    @Test func tagsColumnIsCappedSoTitlesKeepTheirWidth() throws {
        let chats = [
            F.chat("a", "A rather long chat title", project: "Workdeck", age: 60),
            F.chat("b", "Split and gone", project: "old", age: 120, projectExists: false, isSplit: true),
        ]
        let lines = F.home(F.state(F.data(sessions: [], chats: chats)))
        let tagged = try #require(lines.line(containing: "Split and gone"))
        #expect(tagged.plainText.hasSuffix("  split · n…"))
        #expect(CLIText.displayWidth(tagged.plainText) == 64)
        // 64 columns less the marker, project, account, age and a 10-column tags column leave 17 for the title.
        let first = try #require(lines.line(containing: "A rather long"))
        #expect(first.plainText.hasPrefix(" › A rather long ch…  Workdeck"))
        let projectColumns = [(first, "Workdeck"), (tagged, "old")].map { line, project in
            line.plainText.range(of: project)!.lowerBound.utf16Offset(in: line.plainText)
        }
        #expect(projectColumns[0] == projectColumns[1])
    }

    @Test func homeWarnsOnceWithoutTmux() throws {
        var data = F.data()
        data.tmux = nil
        let lines = F.home(F.state(data))
        let warning = try #require(lines.firstIndex { $0.plainText == " ! tmux is not installed: chats over SSH need it." })
        // Under the box, before the sections.
        #expect(lines[warning - 1].plainText.hasPrefix("╰"))
        #expect(lines[warning].spans.first?.role == .waiting)
        #expect(lines[warning + 1].plainText == "   Press i to install it with Homebrew.")
        #expect(lines[warning + 1].spans.first?.role == .dim)
        #expect(!F.home().contains { $0.plainText.contains("tmux is not installed") })
    }

    @Test func homeFitsTenRows() throws {
        var state = F.state()
        // On the newest chat: the box, Recent chats from the top, the hint; Live has no room left.
        var lines = F.home(state, height: 10)
        #expect(lines.count <= 9)
        #expect(lines.map(\.plainText).contains(" › Fix due date colors      Workdeck      main        2m"))
        #expect(lines.line(containing: "Landing hero copy") == nil)
        #expect(lines.last?.plainText.hasPrefix(" ↑↓ select") == true)

        // On the last chat: the rows before it give way.
        state.selection = 6
        lines = F.home(state, height: 10)
        #expect(lines.count <= 9)
        #expect(lines.line(containing: "› Landing hero copy") != nil)
        #expect(lines.line(containing: "Fix due date colors") == nil)

        // On a Live row: Live keeps it in view and drops the rows after it.
        state.selection = 1
        lines = F.home(state, height: 10)
        #expect(lines.count <= 9)
        #expect(lines.line(containing: " › ◐ api-server") != nil)
        #expect(lines.line(containing: "✻ Workdeck") != nil)
        #expect(lines.line(containing: "landing       codex") == nil)

        // Shorter than the box: the box goes before the selection does.
        state.selection = 3
        lines = F.home(state, height: 5)
        #expect(lines.count <= 4)
        #expect(lines.line(containing: "› Fix due date colors") != nil)
        #expect(F.home(state, height: 1).isEmpty)
    }

    @Test func narrowDropsAgeThenProject() throws {
        for width in [61, 60, 55, 50, 40, 20] {
            for line in F.home(width: width) {
                #expect(CLIText.displayWidth(line.plainText) <= width - 1, "\(width): \(line.plainText)")
            }
        }
        let full = try #require(F.home(width: 61).line(containing: "Fix due date colors"))
        #expect(full.plainText.hasSuffix("Workdeck      main        2m"))

        let noAge = try #require(F.home(width: 60).line(containing: "Fix due date colors"))
        #expect(noAge.plainText.hasSuffix("Workdeck      main"))
        let migrate = try #require(F.home(width: 60).line(containing: "Migrate auth tokens"))
        #expect(migrate.plainText.hasSuffix("api-server    main+work   open"))

        let noProject = try #require(F.home(width: 50).line(containing: "Fix due date colors"))
        #expect(!noProject.plainText.contains("Workdeck"))
        #expect(noProject.plainText.hasSuffix("  main"))
        // The box shrinks with the terminal and keeps its right border.
        let box = F.home(width: 50).prefix(5)
        #expect(box.allSatisfy { CLIText.displayWidth($0.plainText) == 49 })
        #expect(box.dropFirst().dropLast().allSatisfy { $0.plainText.hasSuffix(" │") })
    }

    /// The widest name the box keeps (12 columns) at 50 columns: every box line is 49 columns with its right border,
    /// the limits cut before it.
    @Test func twelveCharacterNameKeepsTheBoxAtFiftyColumns() throws {
        var data = F.data()
        data.instances.append(ClaudeInstance.extra(named: "research-lab", home: F.home))
        data.limits.insert(CLILimitsBlock(name: "research-lab", age: 120, windows: F.limits()[0].windows), at: 2)
        let box = Array(F.home(F.state(data), width: 50).prefix(6))
        #expect(box.first?.plainText.hasPrefix("╭─ Workdeck") == true)
        #expect(box.last?.plainText.hasPrefix("╰") == true)
        for line in box {
            #expect(CLIText.displayWidth(line.plainText) == 49, "\(line.plainText)")
        }
        let inner = box.dropFirst().dropLast()
        #expect(inner.count == 4)
        #expect(inner.allSatisfy { $0.plainText.hasSuffix(" │") })
        let lab = try #require(box.line(containing: "research-lab"))
        #expect(lab.plainText.hasPrefix("│ research-lab 5h ███████░░░░░ 62%"))
        #expect(lab.plainText.hasSuffix("… │"))
        #expect(lab.role(of: "research-lab") == .account(2))
    }

    @Test func longStepIsShortenedSoTheAgentCountStays() throws {
        let session = F.session("s", project: "Workdeck", status: .working,
                                action: "Run the whole test suite of the project with coverage on", agents: 3)
        let row = try #require(F.home(F.state(F.data(sessions: [session]))).line(containing: "working"))
        #expect(CLIText.displayWidth(row.plainText) <= 64)
        #expect(row.plainText.hasSuffix("…  ✦3"))
        #expect(row.role(of: "✦3") == .agents)
    }

    @Test func liveHiddenWithoutSessions() {
        let lines = F.home(F.state(F.data(sessions: []))).map(\.plainText)
        #expect(!lines.contains(" Live"))
        #expect(lines[5...6] == ["", " Recent chats"])
        #expect(lines[7].hasPrefix(" › Fix due date colors "))
    }

    @Test func spinnerAdvances() throws {
        var state = F.state()
        for (frame, mark) in ["·", "✢", "✳", "✶", "✻", "✽", "·"].enumerated() {
            state.spinnerFrame = frame
            let row = try #require(F.home(state).line(containing: "NotesPanel"))
            #expect(row.spans[3] == StyledSpan(mark, .working))
        }
        // Waiting and idle marks do not move.
        state.spinnerFrame = 1
        #expect(F.home(state).line(containing: "waiting for you")?.plainText.hasPrefix("   ◐") == true)
        #expect(F.home(state).line(containing: "idle · 12m")?.plainText.hasPrefix("   ·") == true)
    }

    @Test func filterShowsInTheHeaderAndNarrowsRecentChats() throws {
        var state = F.state()
        state.filter = "au"
        let lines = F.home(state).map(\.plainText)
        #expect(lines.contains(" Recent chats   filter: au▏"))
        let header = try #require(lines.firstIndex { $0.hasPrefix(" Recent chats") })
        #expect(lines[(header + 1)...].prefix { !$0.isEmpty } == [" › Migrate auth tokens      api-server    main+work   1d    open"])
        state.filter = "zzz"
        #expect(F.home(state).map(\.plainText).contains("   No chats match \"zzz\"."))
    }

    @Test func titlesAndNamesAreSanitized() throws {
        let chats = [F.chat("a", "Evil\u{1B}[2J\u{202E}title", project: "Workdeck", age: 60)]
        var session = F.session("s", project: "p\u{07}roj", status: .working, action: "Run\u{1B}]0;x\u{07}")
        session.instance = "main"
        let lines = F.home(F.state(F.data(sessions: [session], chats: chats)))
        for line in lines {
            #expect(!line.plainText.unicodeScalars.contains { $0.value < 0x20 || $0.properties.isBidiControl }, "\(line.plainText)")
        }
        #expect(lines.line(containing: "Evil[2Jtitle") != nil)
    }

    @Test func messageShowsUnderTheHints() {
        var state = F.state()
        state.message = StyledLine("No command \"/x\".", .error)
        let lines = F.home(state)
        #expect(lines.last == StyledLine([StyledSpan(" "), StyledSpan("No command \"/x\".", .error)]))
        #expect(lines[lines.count - 2].plainText.hasPrefix(" ↑↓ select"))
    }

    @Test func commandMenuReplacesTheHint() {
        var state = F.state()
        state.commandMenu = "li"
        #expect(F.home(state).suffix(3).map(\.plainText) == [" /li▏", " › /limits      Plan limits of every account", "   /lid         Closed-Lid Mode"])
        #expect(!F.home(state).contains { $0.plainText.hasPrefix(" ↑↓ select") })
        // Nothing matches: the typed line alone, sanitized.
        state.commandMenu = "li\u{1B}[2J\u{202E}"
        #expect(F.home(state).last?.plainText == " /li[2J▏")
    }

    // MARK: Updates

    /// The app's remembered update, in its defaults as the app writes it, read for a command at 1.8.0 (build 141).
    @MainActor
    private func remembered(build: Int, appBuild: Int = 141) throws -> InteractiveData {
        var environment = CLIEnvironment.test()
        environment.appVersion = appBuild > 0 ? "1.8.0" : ""
        environment.appBuild = appBuild
        let update = AvailableUpdate(version: "1.9.0", build: build, date: "2026-12-10", notesHTML: "<li>New</li>")
        environment.appDefaults.set(try JSONEncoder().encode(update), forKey: AvailableUpdate.defaultsKey)
        return InteractiveDataSource().loadWithoutChats(environment)
    }

    /// A newer update the app remembers is one dim line above the hints (settings spec §5.6), read from the app's
    /// defaults, never from the network.
    @Test @MainActor func aNewerRememberedUpdateShowsItsLine() throws {
        let update = try #require(try remembered(build: 142).availableUpdate)
        #expect(update == AvailableUpdate(version: "1.9.0", build: 142, date: "2026-12-10", notesHTML: "<li>New</li>"))
        var data = F.data()
        data.availableUpdate = update
        let lines = F.home(F.state(data))
        #expect(lines.map(\.plainText).suffix(3) == [
            "",
            " Workdeck 1.9.0 is available · /update",
            " ↑↓ select · ⏎ open · tab account · / commands · type to filter",
        ])
        let line = try #require(lines.line(containing: "is available"))
        #expect(line.role(of: "Workdeck 1.9.0 is available · /update") == .dim)
        // It stays with the hints when Home is too short for everything.
        let short = F.home(F.state(data), height: 10)
        #expect(short.map(\.plainText).suffix(2).first == " Workdeck 1.9.0 is available · /update")
        // A version with control characters in it is drawn without them.
        data.availableUpdate?.version = "1.9\u{1B}[2J"
        #expect(F.home(F.state(data)).line(containing: "is available")?.plainText == " Workdeck 1.9[2J is available · /update")
    }

    /// The app forgets an update only at launch, on "not found" or on skip: one not newer than this build shows nothing.
    @Test @MainActor func anOlderOrEqualOneShowsNothing() throws {
        #expect(try remembered(build: 141).availableUpdate == nil)
        #expect(try remembered(build: 140).availableUpdate == nil)
        #expect(!F.home().contains { $0.plainText.contains("is available") })
        // Outside an app (build 0) `/update` refuses: no line offers it.
        #expect(try remembered(build: 142, appBuild: 0).availableUpdate == nil)
    }
}
