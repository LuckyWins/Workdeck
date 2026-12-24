import Foundation
import Testing
@testable import Workdeck

/// The composer at the foot of the chat panel (control room part 3 spec §3, artboards 0 and 0K): the `@` picker, the
/// chips, what Enter sends, the field's states, the drafts per feed and the words after `3 · No…`.
struct ComposerModelTests {
    private static func chat(
        _ id: String, _ name: String, project: String, status: SessionStatus = .idle, inTmux: Bool = true, minutesAgo: Double
    ) -> ComposerChat {
        ComposerChat(sessionID: id, project: project, name: name, status: status, isInTmux: inTmux,
                     lastActivity: fixedNow.addingTimeInterval(-minutesAgo * 60))
    }

    /// 0K's chats: newest first they are review, migrate, links, docs, hero.
    private let chats = [
        chat("docs", "Docs pass for the CLI", project: "Workdeck", status: .working, minutesAgo: 5),
        chat("review", "Review screen polish", project: "Workdeck", minutesAgo: 1),
        chat("migrate", "Add last_seen and migrate", project: "api-server", status: .waiting, minutesAgo: 2),
        chat("links", "Fix the broken links", project: "docs-site", inTmux: false, minutesAgo: 3),
        chat("hero", "new chat", project: "landing", minutesAgo: 10),
    ]

    /// `text` typed in `feed` with the caret at its end.
    private func typed(_ text: String, in feed: ComposerFeed = .everyone, into model: ComposerModel = ComposerModel()) -> ComposerModel {
        var model = model
        model.edit(text, caret: (text as NSString).length, in: feed)
        return model
    }

    private func picker(_ model: ComposerModel, chats: [ComposerChat]? = nil) -> ComposerPicker? {
        let text = model.text(in: .everyone)
        return model.picker(in: .everyone, caret: (text as NSString).length, chats: chats ?? self.chats)
    }

    // MARK: The picker

    @Test func thePickerListsAllThenTheLiveChatsNewestFirst() throws {
        let shown = try #require(picker(typed("@")))
        #expect(shown.entries.map(\.address) == [.all, .chat("review"), .chat("migrate"), .chat("links"), .chat("docs"), .chat("hero")])
        #expect(shown.entries.map(\.name) == [
            "all", "Review screen polish", "Add last_seen and migrate", "Fix the broken links", "Docs pass for the CLI", "new chat",
        ])
        #expect(shown.entries.map(\.project) == [nil, "Workdeck", "api-server", "docs-site", "Workdeck", "landing"])
        #expect(shown.entries.map(\.note) == [
            "3 chats · 1 waits for you", "Workdeck · idle", "api-server · waits for you, won't get it",
            "docs-site · not in Workdeck's tmux", "Workdeck · working", "landing · idle",
        ])
        #expect(shown.highlighted == .all)
        // Mid-text too, after a space; never inside a word (an email address).
        #expect(picker(typed("Ship it @")) != nil)
        #expect(picker(typed("mail me at a@b")) == nil)
        #expect(picker(typed("@all")) != nil)
        #expect(picker(typed("")) == nil)
    }

    @Test func thePickerFiltersByNameAndProject() throws {
        // By name, as 0K types "@Re": the chat is picked first, @all stays on top.
        let byName = try #require(picker(typed("@Re")))
        #expect(byName.entries.map(\.address) == [.all, .chat("review")])
        #expect(byName.highlighted == .chat("review"))
        // By project, either case.
        #expect(picker(typed("@workdeck"))?.entries.map(\.address) == [.all, .chat("review"), .chat("docs")])
        #expect(picker(typed("@LANDING"))?.entries.map(\.address) == [.all, .chat("hero")])
        // A waiting chat matches but is not picked; @all matches as its name begins.
        let api = try #require(picker(typed("@api")))
        #expect(api.entries.map(\.address) == [.all, .chat("migrate")])
        #expect(api.highlighted == nil)
        #expect(picker(typed("@al"))?.highlighted == .all)
        // Nothing matches: the picker closes, so an `@file` for the agent types through.
        #expect(picker(typed("@src/main.swift")) == nil)
    }

    @Test func waitingAndOutsideChatsShowDimmedAndCannotBePicked() throws {
        var model = typed("@")
        let shown = try #require(picker(model))
        #expect(shown.entries.first { $0.address == .chat("migrate") }?.dimmed == .waiting)
        #expect(shown.entries.first { $0.address == .chat("links") }?.dimmed == .notInTmux)
        #expect(shown.entries.filter(\.isPickable).map(\.address) == [.all, .chat("review"), .chat("docs"), .chat("hero")])
        // A click on one does nothing.
        #expect(model.pick(.chat("migrate"), in: .everyone, caret: 1, chats: chats) == nil)
        #expect(model.pick(.chat("links"), in: .everyone, caret: 1, chats: chats) == nil)
        #expect(model.addresses(in: .everyone).isEmpty && model.text(in: .everyone) == "@")
        // ↑↓ walk the pickable lines only, and stop at the ends.
        var walked: [ComposerAddress?] = []
        for offset in [1, 1, 1, 1, -1] {
            model.movePick(by: offset, in: .everyone, caret: 1, chats: chats)
            walked.append(picker(model)?.highlighted)
        }
        #expect(walked == [.chat("review"), .chat("docs"), .chat("hero"), .chat("hero"), .chat("docs")])
        // Typing on starts the walk again from the best match.
        model.edit("@R", caret: 2, in: .everyone)
        #expect(picker(model)?.highlighted == .chat("review"))
    }

    @Test func allCountsTheChatsItIsTriedInAndTheWaitingOnesApart() throws {
        let one = [Self.chat("a", "A", project: "p", minutesAgo: 1), Self.chat("b", "B", project: "p", inTmux: false, minutesAgo: 2)]
        #expect(picker(typed("@"), chats: one)?.entries.first?.note == "1 chat")
        // C33: waiting chats in Workdeck's tmux are counted apart (the writer lists them under Not sent:).
        let mixed = one + [Self.chat("w", "W", project: "p", status: .waiting, minutesAgo: 3),
                           Self.chat("x", "X", project: "p", status: .waiting, minutesAgo: 4)]
        #expect(picker(typed("@"), chats: mixed)?.entries.first?.note == "1 chat · 2 wait for you")
        // Every chat there waits: @all can still be picked, and `↑` stays on.
        let waitingChats = [Self.chat("w", "W", project: "p", status: .waiting, minutesAgo: 1)]
        let waiting = try #require(picker(typed("@"), chats: waitingChats))
        #expect(waiting.entries.first?.note == "0 chats · 1 waits for you")
        #expect(waiting.entries.first?.isPickable == true)
        var model = typed("@")
        _ = model.pick(.all, in: .everyone, caret: 1, chats: waitingChats)
        model.edit("Ship it", caret: 7, in: .everyone)
        #expect(model.field(in: .everyone, chats: waitingChats).canSend)
        #expect(model.submission(in: .everyone, chats: waitingChats) == .send("Ship it", to: ["w"], address: .all(count: 0)))
        // None there: @all is dimmed and nothing is picked first.
        let none = try #require(picker(typed("@"), chats: [Self.chat("b", "B", project: "p", inTmux: false, minutesAgo: 2)]))
        #expect(none.entries.first?.note == "0 chats")
        #expect(none.entries.first?.dimmed == .nobody)
        #expect(none.highlighted == nil)
    }

    // MARK: Other Macs' chats

    private static let mini = ComposerOtherMac(id: .mini, name: "mini", fullName: "Mac mini — sam.rivers", chats: [
        ComposerOtherChat(id: MacChatID.make(.mini, "c1")!, project: "api-server", name: "Tidy the queue", canOpen: true),
        ComposerOtherChat(id: MacChatID.make(.mini, "c2")!, project: "landing", name: "Pricing table on phones", canOpen: false),
    ])
    private static let offline = ComposerOtherMac(id: .studio, name: "studio", fullName: "Mac Studio", chats: [])

    private func others(_ model: ComposerModel, _ others: [ComposerOtherMac] = [mini, offline]) -> ComposerPicker? {
        let text = model.text(in: .everyone)
        return model.picker(in: .everyone, caret: (text as NSString).length, chats: chats, others: others)
    }

    @Test func otherMacsChatsComeAfterThisMacsAndAreNeverPicked() throws {
        var model = typed("@")
        let shown = try #require(others(model))
        #expect(shown.others == [Self.mini], "one without chats has no heading")
        #expect(shown.entries.map(\.address) == picker(model)?.entries.map(\.address))
        // ↓ goes no further than this Mac's last.
        for _ in 0..<9 { model.movePick(by: 1, in: .everyone, caret: 1, chats: chats, others: [Self.mini]) }
        #expect(others(model)?.highlighted == .chat("hero"))
        let before = model
        for chat in Self.mini.chats {
            #expect(model.pick(.chat(chat.id), in: .everyone, caret: 1, chats: chats, others: [Self.mini]) == nil)
        }
        #expect(model == before)
    }

    @Test func aQueryFiltersOtherMacsChats() {
        func found(_ query: String) -> [String]? { others(typed(query))?.others.flatMap(\.chats).map(\.name) }
        #expect(found("@queue") == ["Tidy the queue"], "by title, though nothing here matches")
        #expect(found("@LANDING") == ["Pricing table on phones"], "by project")
        #expect(found("@mini") == ["Tidy the queue", "Pricing table on phones"], "by the Mac's name")
        #expect(found("@rivers") == ["Tidy the queue", "Pricing table on phones"], "by the computer's own")
        #expect(found("@sam.riv") == ["Tidy the queue", "Pricing table on phones"], "over a dot")
        #expect(found("@ini") == nil && found("@ivers") == nil, "within a word of a Mac's name")
        #expect(found("@QUE") == ["Tidy the queue"] && found("@ueu") == ["Tidy the queue"], "a title as this Mac's, anywhere")
        #expect(found("@docs") == [])
        #expect(found("@src/main.swift") == nil && found("@studio") == nil)
        #expect(picker(typed("@queue")) == nil)
        #expect(others(typed("@queue"))?.highlighted == nil, "nothing for Return")
        // @all stands above them, and can still be picked.
        var model = typed("@queue")
        #expect(others(model)?.entries.map(\.address) == [.all])
        model.movePick(by: 1, in: .everyone, caret: 6, chats: chats, others: [Self.mini])
        #expect(others(model)?.highlighted == .all)
        #expect(model.pick(.all, in: .everyone, caret: 6, chats: chats, others: [Self.mini]) == 0)
    }

    @Test func allIsThisMacsChats() {
        #expect(others(typed("@"))?.entries.first?.note == "3 chats on this Mac · 1 waits for you")
        #expect(others(typed("@"), [Self.offline])?.entries.first?.note == "3 chats on this Mac · 1 waits for you")
        #expect(others(typed("@"), [])?.entries.first?.note == "3 chats · 1 waits for you")
        #expect(ControlRoomText.composerAllReach(2, waiting: 0, isOneOfMacs: true) == "2 chats on this Mac")
    }

    @Test func otherMacsNamesStayOnTheScreen() {
        let shown = others(typed("@"))
        for printed in ["\(Self.mini)", String(reflecting: Self.mini), "\(Self.mini.chats)", "\(String(describing: shown))"] {
            for word in ["mini —", "\"mini\"", "Tidy", "landing"] { #expect(!printed.contains(word), "\(word) in \(printed)") }
        }
    }

    @Test func aPickedChatIsAChipNotText() throws {
        var model = typed("@Re")
        #expect(model.pick(.chat("review"), in: .everyone, caret: 3, chats: chats) == 0)
        #expect(model.text(in: .everyone) == "")
        #expect(model.addresses(in: .everyone) == [.chat("review")])
        // Mid-text the mention and the space after it go; the caret stays where the @ was.
        model.edit("please @Do now", caret: 10, in: .everyone)
        #expect(model.pick(.chat("docs"), in: .everyone, caret: 10, chats: chats) == 7)
        #expect(model.text(in: .everyone) == "please now")
        #expect(model.addresses(in: .everyone) == [.chat("review"), .chat("docs")])
        // Picked chats leave the picker; @all too once picked.
        model.edit("please now @", caret: 12, in: .everyone)
        #expect(picker(model)?.entries.map(\.address) == [.all, .chat("migrate"), .chat("links"), .chat("hero")])
        #expect(model.pick(.all, in: .everyone, caret: 12, chats: chats) == 11)
        model.edit("please now @", caret: 12, in: .everyone)
        #expect(picker(model)?.entries.map(\.address) == [.chat("migrate"), .chat("links"), .chat("hero")])
        // The titles are addresses: what is sent is the text alone.
        model.edit("please now", caret: 10, in: .everyone)
        guard case let .send(text, _, _)? = model.submission(in: .everyone, chats: chats) else {
            Issue.record("nothing to send")
            return
        }
        #expect(text == "please now")
    }

    @Test func atAllAndASpaceBecomeItsChip() {
        var model = ComposerModel()
        #expect(model.edit("@all ", caret: 5, in: .everyone) == 0)
        #expect(model.text(in: .everyone) == "")
        #expect(model.addresses(in: .everyone) == [.all])
        // Any case, after spaces or picked chips; once only.
        var spaced = ComposerModel()
        #expect(spaced.edit("  @ALL ", caret: 7, in: .everyone) == 2)
        #expect(spaced.addresses(in: .everyone) == [.all])
        var afterChip = typed("@Re")
        _ = afterChip.pick(.chat("review"), in: .everyone, caret: 3, chats: chats)
        #expect(afterChip.edit("@all ", caret: 5, in: .everyone) == 0)
        #expect(afterChip.addresses(in: .everyone) == [.chat("review"), .all])
        // After a word it stays text: "ping @all reviewers" to one picked chat is no message to every chat.
        var later = typed("@Re")
        _ = later.pick(.chat("review"), in: .everyone, caret: 3, chats: chats)
        #expect(later.edit("ping @all ", caret: 10, in: .everyone) == 10)
        later.edit("ping @all reviewers", caret: 19, in: .everyone)
        #expect(later.text(in: .everyone) == "ping @all reviewers")
        #expect(later.addresses(in: .everyone) == [.chat("review")])
        #expect(later.submission(in: .everyone, chats: chats)
                == .send("ping @all reviewers", to: ["review"], address: .chats(["review"])))
        // The picker still makes it a chip there.
        var picked = typed("ping @al")
        #expect(picked.pick(.all, in: .everyone, caret: 8, chats: chats) == 5)
        #expect(picked.addresses(in: .everyone) == [.all])
        #expect(picked.text(in: .everyone) == "ping ")
        // In a chat's feed `@` is the agent's (Claude Code's file mentions): text, no picker.
        var chatModel = ComposerModel()
        #expect(chatModel.edit("@all ", caret: 5, in: .chat("review")) == 5)
        #expect(chatModel.text(in: .chat("review")) == "@all ")
        #expect(chatModel.addresses(in: .chat("review")).isEmpty)
        #expect(chatModel.picker(in: .chat("review"), caret: 1, chats: chats) == nil)
    }

    @Test func escClosesThePickerForItsMentionOnly() {
        var model = typed("@Re")
        model.closePicker(in: .everyone, caret: 3)
        #expect(picker(model) == nil)
        // Typing on in the same mention keeps it closed, and a space after `@all` stays text.
        model.edit("@Rev", caret: 4, in: .everyone)
        #expect(picker(model) == nil)
        // A new mention opens it.
        model.edit("@Rev @", caret: 6, in: .everyone)
        #expect(picker(model) != nil)
        // So does the same place once its @ was gone.
        model.edit("", caret: 0, in: .everyone)
        model.edit("@", caret: 1, in: .everyone)
        #expect(picker(model) != nil)
        var all = typed("@all")
        all.closePicker(in: .everyone, caret: 4)
        #expect(all.edit("@all ", caret: 5, in: .everyone) == 5)
        #expect(all.addresses(in: .everyone).isEmpty)
    }

    @Test func deleteAtTheStartRemovesTheLastChip() {
        var model = typed("@Re")
        _ = model.pick(.chat("review"), in: .everyone, caret: 3, chats: chats)
        model.edit("@", caret: 1, in: .everyone)
        _ = model.pick(.all, in: .everyone, caret: 1, chats: chats)
        #expect(model.addresses(in: .everyone) == [.chat("review"), .all])
        var removed = model.removeLastAddress(in: .everyone)
        #expect(removed)
        #expect(model.addresses(in: .everyone) == [.chat("review")])
        removed = model.removeLastAddress(in: .everyone)
        #expect(removed)
        removed = model.removeLastAddress(in: .everyone)
        #expect(!removed)
        // A chip's own button.
        model.edit("@", caret: 1, in: .everyone)
        _ = model.pick(.all, in: .everyone, caret: 1, chats: chats)
        model.remove(.all, in: .everyone)
        #expect(model.addresses(in: .everyone).isEmpty)
    }

    // MARK: Sending

    @Test func everyoneNeedsAnAddress() {
        var model = typed("Commit what you have")
        #expect(model.field(in: .everyone, chats: chats) == ComposerField(
            isEnabled: true, placeholder: "Message @all, or @chat…", canSend: false, help: "Write @all or @chat"
        ))
        #expect(model.submission(in: .everyone, chats: chats) == nil)
        model.edit("@ Commit what you have", caret: 1, in: .everyone)
        _ = model.pick(.all, in: .everyone, caret: 1, chats: chats)
        #expect(model.field(in: .everyone, chats: chats) == ComposerField(
            isEnabled: true, placeholder: "Message @all, or @chat…", canSend: true, help: nil
        ))
        // An empty field says what it needs too.
        #expect(ComposerModel().field(in: .everyone, chats: chats).help == "Write @all or @chat")
    }

    @Test func aCommandGoesToOneChatOnly() {
        func addressed(_ addresses: [ComposerAddress], _ text: String) -> ComposerModel {
            var model = ComposerModel()
            for address in addresses {
                model.edit("@", caret: 1, in: .everyone)
                _ = model.pick(address, in: .everyone, caret: 1, chats: chats)
            }
            model.edit(text, caret: (text as NSString).length, in: .everyone)
            return model
        }
        for command in ["/clear", "!git status", "  /compact"] {
            for addresses in [[ComposerAddress.all], [.chat("review"), .chat("docs")], [.chat("review"), .all]] {
                let model = addressed(addresses, command)
                #expect(model.field(in: .everyone, chats: chats).canSend == false, "\(command) to \(addresses)")
                #expect(model.field(in: .everyone, chats: chats).help == "Commands go to one chat at a time")
                #expect(model.submission(in: .everyone, chats: chats) == nil)
            }
            let one = addressed([.chat("review")], command)
            #expect(one.field(in: .everyone, chats: chats).canSend)
            #expect(one.submission(in: .everyone, chats: chats) == .send(
                command.trimmingCharacters(in: .whitespaces), to: ["review"], address: .chats(["review"])
            ))
            // A chat's own feed is one chat.
            let own = typed(command, in: .chat("review"))
            #expect(own.field(in: .chat("review"), chats: chats).canSend)
        }
        // A slash later in the text is no command.
        #expect(addressed([.all], "see a/b and !this").field(in: .everyone, chats: chats).canSend)
    }

    @Test func spacesOnlyCannotBeSent() {
        for blank in ["", "   ", " \n\t "] {
            let own = typed(blank, in: .chat("review"))
            #expect(own.field(in: .chat("review"), chats: chats) == ComposerField(
                isEnabled: true, placeholder: "Message this chat…", canSend: false, help: nil
            ))
            #expect(own.submission(in: .chat("review"), chats: chats) == nil)
            var everyone = typed("@")
            _ = everyone.pick(.all, in: .everyone, caret: 1, chats: chats)
            everyone.edit(blank, caret: (blank as NSString).length, in: .everyone)
            #expect(everyone.field(in: .everyone, chats: chats).canSend == false)
            #expect(everyone.field(in: .everyone, chats: chats).help == nil)
        }
    }

    @Test func addressesAreResolvedWhenSent() {
        var model = typed("@Do")
        _ = model.pick(.chat("docs"), in: .everyone, caret: 3, chats: chats)
        model.edit("@", caret: 1, in: .everyone)
        _ = model.pick(.all, in: .everyone, caret: 1, chats: chats)
        model.edit("  Commit what you have before 21:00, please.\n", caret: 0, in: .everyone)
        // @all: every live chat in Workdeck's tmux now, newest first, the waiting one too (the writer says it was
        // skipped); a chat outside it is not addressed. The text without its edges' spaces.
        // `.all(count:)` counts the chats it is tried in: live, in Workdeck's tmux, not waiting.
        #expect(model.submission(in: .everyone, chats: chats) == .send(
            "Commit what you have before 21:00, please.", to: ["review", "migrate", "docs", "hero"], address: .all(count: 3)
        ))
        // As the chats stand at sending: a chat that left tmux is no longer in @all.
        let moved = chats.map { $0.sessionID == "hero" ? Self.chat("hero", "new chat", project: "landing", inTmux: false, minutesAgo: 10) : $0 }
        #expect(model.submission(in: .everyone, chats: moved) == .send(
            "Commit what you have before 21:00, please.", to: ["review", "migrate", "docs"], address: .all(count: 2)
        ))
        // Picked chats in the picker's order; one that ended since stays addressed, last (the writer says ended).
        var picked = typed("@Re")
        _ = picked.pick(.chat("review"), in: .everyone, caret: 3, chats: chats)
        picked.edit("@Do", caret: 3, in: .everyone)
        _ = picked.pick(.chat("docs"), in: .everyone, caret: 3, chats: chats)
        picked.edit("Ship it", caret: 7, in: .everyone)
        #expect(picked.submission(in: .everyone, chats: chats) == .send("Ship it", to: ["review", "docs"], address: .chats(["review", "docs"])))
        let reviewEnded = chats.filter { $0.sessionID != "review" }
        #expect(picked.submission(in: .everyone, chats: reviewEnded) == .send("Ship it", to: ["docs", "review"], address: .chats(["review", "docs"])))
        // A chat's own feed.
        #expect(typed("Ship it", in: .chat("docs")).submission(in: .chat("docs"), chats: chats) == .send("Ship it", to: ["docs"], address: .chat))
        // @all with no chat in Workdeck's tmux reaches nobody: nothing to send.
        let outside = chats.map { Self.chat($0.sessionID, $0.name, project: $0.project, status: $0.status, inTmux: false, minutesAgo: 1) }
        var all = typed("@")
        _ = all.pick(.all, in: .everyone, caret: 1, chats: chats)
        all.edit("Ship it", caret: 7, in: .everyone)
        // C29: `↑` is off and says why.
        #expect(all.field(in: .everyone, chats: outside) == ComposerField(
            isEnabled: true, placeholder: "Message @all, or @chat…", canSend: false, help: "No chats in Workdeck's tmux"
        ))
        #expect(all.submission(in: .everyone, chats: outside) == nil)
        // A picked chat outside it is still addressed: the writer says it is not in Workdeck's tmux.
        #expect(model.submission(in: .everyone, chats: outside) == .send(
            "Commit what you have before 21:00, please.", to: ["docs"], address: .all(count: 0)
        ))
    }

    // MARK: The field

    @Test func theFieldSaysWhyAChatCannotBeWrittenTo() {
        func field(_ id: String, chats: [ComposerChat]? = nil) -> ComposerField {
            typed("a draft", in: .chat(id)).field(in: .chat(id), chats: chats ?? self.chats)
        }
        #expect(field("review") == ComposerField(isEnabled: true, placeholder: "Message this chat…", canSend: true, help: nil))
        // A working chat takes the message (Claude Code queues it).
        #expect(field("docs") == ComposerField(isEnabled: true, placeholder: "Message this chat…", canSend: true, help: nil))
        #expect(field("migrate") == ComposerField(isEnabled: false, placeholder: "Answer the question above first", canSend: false, help: nil))
        #expect(field("links") == ComposerField(isEnabled: false, placeholder: "Not in Workdeck's tmux", canSend: false, help: nil))
        #expect(field("gone") == ComposerField(isEnabled: false, placeholder: "This chat ended", canSend: false, help: nil))
        // A chat outside Workdeck's tmux that waits says it is outside (0K, panel 6).
        let waitingOutside = [Self.chat("links", "Fix the broken links", project: "docs-site", status: .waiting, inTmux: false, minutesAgo: 3)]
        #expect(field("links", chats: waitingOutside).placeholder == "Not in Workdeck's tmux")
        // Disabled, nothing is sent; the draft is kept for when the chat is free again.
        let waiting = typed("a draft", in: .chat("migrate"))
        #expect(waiting.submission(in: .chat("migrate"), chats: chats) == nil)
        #expect(waiting.text(in: .chat("migrate")) == "a draft")
    }

    @Test func afterNoTheFieldTakesWhatToDoInstead() {
        var model = typed("a draft", in: .chat("migrate"))
        let turn = model.focusTurn
        model.beginInstead(sessionID: "migrate", in: .chat("migrate"))
        #expect(model.focusTurn != turn, "the field did not ask for the keyboard")
        #expect(model.isInstead(in: .chat("migrate")) && model.insteadChat == "migrate")
        // Enabled although the chat still reads as waiting (Claude Code sends no hook on No).
        #expect(model.text(in: .chat("migrate")) == "")
        #expect(model.field(in: .chat("migrate"), chats: chats) == ComposerField(
            isEnabled: true, placeholder: "Tell Claude what to do instead…", canSend: false, help: nil
        ))
        model.edit(" Use the staging database ", caret: 0, in: .chat("migrate"))
        #expect(model.field(in: .chat("migrate"), chats: chats).canSend)
        #expect(model.submission(in: .chat("migrate"), chats: chats) == .instead("Use the staging database", sessionID: "migrate"))
        // Sent: it ends, and the draft that was put aside comes back.
        model.sent(in: .chat("migrate"))
        #expect(!model.isInstead(in: .chat("migrate")) && model.insteadChat == nil)
        #expect(model.text(in: .chat("migrate")) == "a draft")
        #expect(model.field(in: .chat("migrate"), chats: chats).placeholder == "Answer the question above first")
        // Esc ends it too.
        model.beginInstead(sessionID: "migrate", in: .chat("migrate"))
        model.edit("never mind", caret: 10, in: .chat("migrate"))
        model.endInstead()
        #expect(model.text(in: .chat("migrate")) == "a draft")
    }

    /// `No…` answered from here, then the chat's own feed shown (the "instead" state ended with the feed it began in):
    /// Claude Code sends no hook on No, so the chat still reads as waiting, and its own field takes what to do instead.
    @Test func aChatAnsweredNoFromHereTakesWhatToDoInsteadInItsOwnFeed() {
        var model = typed(" Use the staging database ", in: .chat("migrate"))
        #expect(model.field(in: .chat("migrate"), chats: chats, answeredNo: ["migrate"]) == ComposerField(
            isEnabled: true, placeholder: "Tell Claude what to do instead…", canSend: true, help: nil
        ))
        #expect(model.submission(in: .chat("migrate"), chats: chats, answeredNo: ["migrate"])
                == .instead("Use the staging database", sessionID: "migrate"))
        #expect(model.field(in: .chat("migrate"), chats: chats, answeredNo: ["migrate"]) != model.field(in: .chat("migrate"), chats: chats))
        // Without it: answer first. A chat that no longer waits gets a message as before; one outside tmux or ended
        // stays off; the explicit state is not begun.
        #expect(model.field(in: .chat("migrate"), chats: chats).placeholder == "Answer the question above first")
        #expect(model.submission(in: .chat("migrate"), chats: chats) == nil)
        let review = typed("Commit it", in: .chat("review"))
        #expect(review.submission(in: .chat("review"), chats: chats, answeredNo: ["review"]) == .send("Commit it", to: ["review"], address: .chat))
        let outside = [Self.chat("migrate", "Add last_seen and migrate", project: "api-server", status: .waiting, inTmux: false, minutesAgo: 2)]
        #expect(model.field(in: .chat("migrate"), chats: outside, answeredNo: ["migrate"]).placeholder == "Not in Workdeck's tmux")
        #expect(model.submission(in: .chat("migrate"), chats: [], answeredNo: ["migrate"]) == nil)
        #expect(!model.isInstead(in: .chat("migrate")) && model.insteadChat == nil)
        // Only the chat's own feed: Everyone is as it was.
        #expect(model.field(in: .everyone, chats: chats, answeredNo: ["migrate"]).placeholder == ControlRoomText.composerEveryone)
        // Sent: the feed's draft goes.
        model.sent(in: .chat("migrate"))
        #expect(model.text(in: .chat("migrate")) == "")
    }

    @Test func insteadInEveryonePutsTheChipsAside() {
        var model = typed("@")
        _ = model.pick(.all, in: .everyone, caret: 1, chats: chats)
        model.edit("for everyone", caret: 12, in: .everyone)
        model.beginInstead(sessionID: "migrate", in: .everyone)
        #expect(model.addresses(in: .everyone).isEmpty)
        #expect(model.text(in: .everyone) == "")
        #expect(model.field(in: .everyone, chats: chats).placeholder == "Tell Claude what to do instead…")
        model.edit("@", caret: 1, in: .everyone)
        #expect(model.picker(in: .everyone, caret: 1, chats: chats) == nil)
        model.edit("Skip the migration", caret: 18, in: .everyone)
        #expect(model.submission(in: .everyone, chats: chats) == .instead("Skip the migration", sessionID: "migrate"))
        model.sent(in: .everyone)
        #expect(model.addresses(in: .everyone) == [.all])
        #expect(model.text(in: .everyone) == "for everyone")
    }

    @Test func draftsAreKeptPerFeed() {
        var model = typed("for review", in: .chat("review"))
        model.edit("for docs", caret: 8, in: .chat("docs"))
        model.edit("@", caret: 1, in: .everyone)
        _ = model.pick(.all, in: .everyone, caret: 1, chats: chats)
        model.edit("for everyone", caret: 12, in: .everyone)
        #expect(model.text(in: .chat("review")) == "for review")
        #expect(model.text(in: .chat("docs")) == "for docs")
        #expect(model.text(in: .everyone) == "for everyone")
        #expect(model.addresses(in: .everyone) == [.all])
        #expect(model.addresses(in: .chat("review")).isEmpty)
        // Sending clears that feed's draft only, chips included.
        model.sent(in: .everyone)
        #expect(model.text(in: .everyone) == "" && model.addresses(in: .everyone).isEmpty)
        #expect(model.text(in: .chat("review")) == "for review")
        model.sent(in: .chat("review"))
        #expect(model.text(in: .chat("review")) == "")
        #expect(model.text(in: .chat("docs")) == "for docs")
    }

    @Test func theModelDescribesNoText() {
        var model = typed("@")
        _ = model.pick(.chat("review"), in: .everyone, caret: 1, chats: chats)
        model.edit("secret plan", caret: 11, in: .everyone)
        model.edit("hidden words", caret: 12, in: .chat("docs"))
        model.beginInstead(sessionID: "migrate", in: .chat("migrate"))
        model.edit("private answer", caret: 14, in: .chat("migrate"))
        var dumped = ""
        dump(model, to: &dumped)
        for described in [String(describing: model), String(reflecting: model), dumped] {
            for word in ["secret", "hidden", "private"] {
                #expect(!described.contains(word), "\(word) in \(described)")
            }
        }
        #expect(Mirror(reflecting: model).children.allSatisfy { !"\($0.value)".contains("secret") })
        // Nor do the picker's lines, the chats or what Enter sends.
        let entry = picker(typed("@"))?.entries.last
        let shown = [String(describing: chats), String(describing: entry as Any),
                     String(describing: model.submission(in: .chat("migrate"), chats: chats) as Any)]
        for described in shown {
            #expect(!described.contains("Review") && !described.contains("new chat") && !described.contains("private"))
        }
        var dumpedChats = ""
        dump(chats, to: &dumpedChats)
        #expect(!dumpedChats.contains("Review") && !dumpedChats.contains("Docs pass"))
    }
}
