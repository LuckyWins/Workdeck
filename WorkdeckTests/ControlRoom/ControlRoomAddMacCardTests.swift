import AppKit
import SwiftUI
import Testing
@testable import Workdeck

/// The Add a Mac card (other Macs spec §5, artboards 0B and 0B′): its keys, its fields, what an error offers, and what stays of
/// it in a short window. What it looks for and adds is `AddMacModelTests`'. One test at a time, as every card's.
@MainActor
@Suite(.serialized)
struct ControlRoomAddMacCardTests {
    private typealias Views = ControlRoomGridViewsTests
    private typealias Cards = ControlRoomNewChatCardTests
    private let cards = ControlRoomNewChatCardTests()
    private let macs: ControlRoomMacsFixture

    init() throws {
        macs = try ControlRoomMacsFixture()
    }

    private static func password(in window: NSWindow) -> ControlRoomPlainLineField.SecureField? {
        window.contentView.flatMap { Views.views(ControlRoomPlainLineField.SecureField.self, in: $0).first }
    }

    private static func line(in window: NSWindow) -> NSTextField? { Cards.field(ControlRoomText.addMacPlaceholder, in: window) }

    private static func hasKeyboard(_ field: NSTextField?, in window: NSWindow) -> Bool {
        field?.currentEditor().map { $0 === window.firstResponder } ?? false
    }

    /// Control Room's window with the card open on every Mac there is.
    private func open(_ grid: ControlRoomGridController, in window: NSWindow) async throws -> AddMacModel {
        grid.macs = macs.macs
        try #require(grid.openAddMac())
        guard case let .addMac(model) = grid.dialogs.open else { throw CocoaError(.fileNoSuchFile) }
        macs.announce()
        await Views.expectSoon("the line did not take the keyboard") { Self.hasKeyboard(Self.line(in: window), in: window) }
        await Views.expectSoon { Cards.stop("office-mini, through gate.example.com", in: window) != nil }
        return model
    }

    /// The card alone over an area of `size`, with what it says, copies and opens.
    private func showCard(
        _ size: CGSize = CGSize(width: 900, height: 800), _ body: (NSWindow, AddMacModel, Heard) async throws -> Void
    ) async throws {
        let (dialogs, heard) = (ControlRoomDialogs(), Heard())
        let model = AddMacModel(sources: macs.sources)
        dialogs.show(.addMac(model))
        macs.announce()
        let host = ControlRoomCardHost(onTakeKeyboard: { _ in }, onActions: { dialogs.cardActions($0, opening: 1) })
        let view = ControlRoomAddMacCard(model: model, dialogs: dialogs)
            .environment(\.controlRoomCardHost, host)
            .environment(\.controlRoomAnnounce, ControlRoomAnnounce { heard.said.append($0) })
            .environment(\.controlRoomCopy, ControlRoomCopy(taker: ObjectIdentifier(heard)) { heard.copied.append($0) })
            .environment(\.openURL, OpenURLAction { heard.opened.append($0); return .handled })
            .preferredColorScheme(.dark)
        try await Views.show(view, size: size) { window in
            window.appearance = NSAppearance(named: .darkAqua)
            await Views.expectSoon { Cards.stop("office-mini", in: window) != nil }
            try await body(window, model, heard)
        }
        dialogs.discard()
    }

    @MainActor private final class Heard {
        var said: [String] = []
        var copied: [String] = []
        var opened: [URL] = []
    }

    // MARK: Keys

    /// From the pick to the added Mac, by keys and by a click: the password goes where it does not show.
    @Test func returnAdds() async throws {
        macs.addsForReal()
        defer { macs.controller.stop() }
        try await cards.showWindow { window, _, grid in
            let model = try await open(grid, in: window)
            macs.adder.refusals = [.needsPassword]
            Views.click(try #require(Cards.stop("Mac mini", in: window)), in: window)
            let user = { Cards.field(ControlRoomText.addMacUser, in: window) }
            await Views.expectSoon("the name did not take the keyboard") { Self.hasKeyboard(user(), in: window) }
            #expect(user()?.stringValue == "" && user()?.placeholderAttributedString?.string ?? user()?.placeholderString == "sam")
            #expect(Cards.stop("Mac mini", in: window)?.accessibilityValue() as? Int == 1)
            // Nothing to add with yet.
            Cards.return(in: window)
            #expect(!model.isAdding && macs.adder.calls.count == 1)
            for character in "sam" { Cards.type(character, in: window) }
            Cards.return(in: window)
            await Views.expectSoon("the password did not take the keyboard") { Self.hasKeyboard(Self.password(in: window), in: window) }
            for character in "hunter2" { Cards.type(character, in: window) }
            #expect(model.password == "hunter2" && model.line.isEmpty)
            let gate = TestGate()
            macs.adder.gate = gate.wait
            Cards.return(in: window)
            Cards.return(in: window)
            #expect(model.isAdding)
            await Views.expectSoon { Self.password(in: window)?.isEnabled == false }
            gate.open()
            // The card stays for the Mac's name, with the keyboard in it.
            await Views.expectSoon("no last step") { Self.hasKeyboard(Cards.field(ControlRoomText.renameMacField, in: window), in: window) }
            #expect(grid.dialogs.open != nil && Self.password(in: window) == nil)
            (window.firstResponder as? NSTextView)?.selectAll(nil)
            for character in "Attic" { Cards.type(character, in: window) }
            try await Task.sleep(for: .milliseconds(550))
            Cards.return(in: window)
            await Views.expectSoon("the card did not close") { grid.dialogs.open == nil }
            #expect(macs.controller.macs.map(\.name) == ["Attic"])
            #expect(macs.adder.calls.suffix(2) == [
                .signIn(.found(name: "Mac mini", address: SSHAddress("mac-mini.local")!), user: "sam", password: "hunter2"), .add(.mini),
            ])
            #expect(!macs.isLooking && macs.adder.openLogins == 0)
        }
    }

    /// Pressed for the step before: the one that names the Mac and says what is missing there would go unread.
    @Test func theLastStepIgnoresKeysAtFirst() async throws {
        macs.addsForReal()
        defer { macs.controller.stop() }
        try await cards.showWindow { window, _, grid in
            let model = try await open(grid, in: window)
            model.picked = ControlRoomMacsFixture.mini
            await Views.expectSoon { model.canAdd }
            #expect(await model.add())
            Cards.return(in: window)
            Cards.escape(in: window)
            Cards.commandReturn(in: window)
            await ControlRoomHosting.poll(timeout: .milliseconds(100)) { false }
            #expect(model.step != .form && grid.dialogs.isAddingMac, "it closed unread")
            try await Task.sleep(for: .milliseconds(550))
            Cards.escape(in: window)
            #expect(grid.dialogs.open == nil)
        }
    }

    /// Under the line, before anything is pressed.
    @Test func aNameWithASpaceIsToldInTheCard() async throws {
        try await showCard { window, model, _ in
            model.line = "Sam Rivers@studio.local"
            await Views.expectSoon("nothing says so") {
                ((try? Cards.lines(inPiecesOfTheCardOf: window)) ?? []).contains { $0.shows("no spaces") }
            }
        }
    }

    /// What is typed is looked for at once, and a wrong password stays with the keyboard in it.
    @Test func returnLooksForWhatWasTyped() async throws {
        try await cards.showWindow { window, _, grid in
            let model = try await open(grid, in: window)
            macs.adder.refusals = [.needsPassword, .wrongPassword(user: "kim")]
            for character in "kim@10.0.0.2" { Cards.type(character, in: window) }
            Cards.return(in: window)
            await Views.expectSoon { model.way == .password("10.0.0.2") }
            // What is typed on goes to the line still: it may be more of the address.
            await ControlRoomHosting.poll(timeout: .milliseconds(100)) { false }
            #expect(Self.hasKeyboard(Self.line(in: window), in: window))
            Cards.return(in: window)
            await Views.expectSoon { Self.hasKeyboard(Self.password(in: window), in: window) }
            for character in "hunter1" { Cards.type(character, in: window) }
            Cards.return(in: window)
            await Views.expectSoon { model.error == .wrongPassword(user: "kim") }
            await Views.expectSoon { Self.hasKeyboard(Self.password(in: window), in: window) }
            #expect(Self.password(in: window)?.stringValue == "hunter1" && grid.dialogs.open != nil)
            #expect(Cards.field(ControlRoomText.addMacUser, in: window)?.stringValue == "kim")
        }
    }

    @Test func escCloses() async throws {
        try await cards.showWindow { window, _, grid in
            let before = window.firstResponder
            _ = try await open(grid, in: window)
            macs.adder.refusals = [.needsPassword]
            Views.click(try #require(Cards.stop("Mac mini", in: window)), in: window)
            await Views.expectSoon { Self.hasKeyboard(Cards.field(ControlRoomText.addMacUser, in: window), in: window) }
            Cards.tab(in: window)
            await Views.expectSoon { Self.hasKeyboard(Self.password(in: window), in: window) }
            for character in "hunter2" { Cards.type(character, in: window) }
            let field = try #require(Self.password(in: window))
            // A click on the dim is a slip, now that something was typed.
            grid.dialogs.dimClicked()
            #expect(grid.dialogs.open != nil)
            Cards.commandN(in: window)
            guard case .addMac = grid.dialogs.open else { return #expect(Bool(false), "⌘N opened another card") }
            Cards.escape(in: window)
            #expect(grid.dialogs.open == nil && !macs.isLooking)
            await Views.expectSoon("the keyboard did not go back") { Views.shownCard(in: window) == nil && window.firstResponder === before }
            #expect(field.stringValue.isEmpty, "The field kept the password")
            #expect(macs.adder.calls.count == 1)
        }
    }

    /// ⌘W, and Workdeck's end.
    @Test func closingTheWindowForgetsThePassword() async throws {
        try await cards.showWindow { window, _, grid in
            let model = try await open(grid, in: window)
            model.password = "hunter2"
            grid.windowOpenChanged(false)
            #expect(model.password.isEmpty && !macs.isLooking && grid.dialogs.open == nil)
        }
    }

    @Test func tabWalksRowsAndFields() async throws {
        try await cards.showWindow { window, _, grid in
            let model = try await open(grid, in: window)
            macs.adder.refusals = [.needsPassword]
            for (index, name) in ["Mac mini, mac-mini.local", "Studio, studio.local", "office-mini, through gate.example.com"].enumerated() {
                Cards.tab(in: window)
                let stop = try #require(window.firstResponder as? ControlRoomCardStop.Stop)
                #expect(stop.accessibilityLabel() == name && stop.accessibilityRole() == .radioButton)
                #expect(stop.accessibilityValue() as? Int == 0, "\(index)")
            }
            Cards.type(" ", in: window)
            #expect(model.picked == ControlRoomMacsFixture.office)
            await Views.expectSoon { Self.hasKeyboard(Cards.field(ControlRoomText.addMacUser, in: window), in: window) }
            for _ in 0..<2 { Cards.tab(in: window) }
            #expect((window.firstResponder as? ControlRoomCardStop.Stop)?.accessibilityLabel()?.hasPrefix("Mac mini") == true)
            for field in [ControlRoomText.addMacPassword, ControlRoomText.addMacUser, ControlRoomText.addMacPlaceholder] {
                Cards.tab(.shift, in: window)
                #expect((window.firstResponder as? NSView)?.enclosingField?.accessibilityLabel() == field)
            }
        }
    }

    // MARK: What it says

    @Test func thePasswordIsOnlyDots() async throws {
        try await showCard { window, model, _ in
            macs.adder.refusals = [.needsPassword]
            macs.adder.configuredUser = "sam"
            model.picked = ControlRoomMacsFixture.mini
            // The name is there, so the password is next.
            await Views.expectSoon { Self.hasKeyboard(Self.password(in: window), in: window) }
            let field = try #require(Self.password(in: window))
            let editor = try #require(field.currentEditor() as? NSTextView)
            editor.insertText("hunter2", replacementRange: NSRange(location: 0, length: 0))
            #expect(model.password == "hunter2")
            #expect(field.accessibilityLabel() == "Password on that Mac" && (field.accessibilityValue() ?? "").isEmpty && field.accessibilityNumberOfCharacters() == 0)
            #expect(!editor.allowsUndo)
            #expect(try !Cards.lines(in: window).contains { $0.text.contains("hunter") })
        }
    }

    @Test func anErrorIsReadAloud() async throws {
        try await showCard { window, model, heard in
            macs.adder.refusals = [.noAnswer, .notInstalled, .localNetwork]
            model.picked = ControlRoomMacsFixture.mini
            await Views.expectSoon { heard.said == ["Mac mini doesn't answer. Is it awake, and on this network or VPN?"] }
            // Each with what helps, a stop of Tab.
            try Cards.press(ControlRoomText.addMacTryAgain, in: window)
            await Views.expectSoon { heard.said.count == 2 && Cards.stop(ControlRoomText.addMacCopyCommand, in: window) != nil }
            try Cards.press(ControlRoomText.addMacCopyCommand, in: window)
            let readme = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                .appending(path: "README.md")
            #expect(heard.copied.count == 1)
            #expect(try String(contentsOf: readme, encoding: .utf8).components(separatedBy: "\n").contains(heard.copied[0]))
            // Installed there meanwhile: the same row looks again.
            Views.click(try #require(Cards.stop("Mac mini", in: window)), in: window)
            await Views.expectSoon { heard.said.count == 3 && Cards.stop(ControlRoomText.addMacOpenSettings, in: window) != nil }
            try Cards.press(ControlRoomText.addMacOpenSettings, in: window)
            #expect(heard.opened == [ControlRoomAddMacCard.localNetworkSettings])
            #expect(macs.adder.calls.count == 3)
            macs.adder.refusals = [.updateHere]
            Views.click(try #require(Cards.stop("Studio", in: window)), in: window)
            await Views.expectSoon { heard.said.last == "Workdeck on this Mac is too old for this. Update it first." }
        }
    }

    /// Whom it tried and the two usual reasons, in one place, and the button that tries again.
    @Test func aRefusalNamesTheUser() async throws {
        try await showCard { window, model, heard in
            macs.adder.refusals = [.needsPassword, .wrongPassword(user: "sam")]
            model.picked = ControlRoomMacsFixture.mini
            await Views.expectSoon { Self.password(in: window) != nil }
            (model.user, model.password) = ("sam", "hunter2")
            #expect(await !model.add())
            await Views.expectSoon { heard.said.last == MacAddError.wrongPassword(user: "sam").message("Mac mini") }
            await Views.expectSoon("\(try Cards.lines(inTheCardOf: window).map(\.text))") {
                let text = (try? Cards.lines(inPiecesOfTheCardOf: window).map(\.text).joined(separator: " ")) ?? ""
                return ["did not let", "Remote Login", "Try Again"].allSatisfy(text.contains)
            }
        }
    }

    /// Before anything is picked: what to do on the other Mac. After: its short name and what is missing there.
    @Test func theCardTellsTheWay() async throws {
        macs.addsForReal()
        defer { macs.controller.stop() }
        try await showCard { window, model, heard in
            let first = try Cards.lines(inPiecesOfTheCardOf: window).map(\.text).joined(separator: " ")
            #expect(first.contains("On the other Mac") && first.contains("1. Open Workdeck") && first.contains("2. Turn on Remote Login"), "\(first)")
            model.picked = ControlRoomMacsFixture.mini
            await Views.expectSoon { model.canAdd }
            #expect(await model.add())
            await Views.expectSoon { heard.said.last == "Mac mini is added" }
            await macs.says(hooks: false, tmux: true)
            await Views.expectSoon("\(try Cards.lines(inTheCardOf: window).map(\.text))") {
                let text = (try? Cards.lines(inPiecesOfTheCardOf: window).map(\.text).joined(separator: " ")) ?? ""
                return ["Mac mini is added", "Short name", "Session hooks are off there", "On that Mac: open Workdeck", "Codex", "Done"].allSatisfy(text.contains)
            }
            // Connected there while the card shows.
            await macs.says(hooks: true, tmux: true)
            #expect(await yields { macs.clock.left.contains(OtherMacs.pause) })
            macs.clock.advance(by: OtherMacs.pause)
            await Views.expectSoon("the card did not follow") {
                ((try? Cards.lines(inPiecesOfTheCardOf: window)) ?? []).contains { $0.shows("Its chats are in the list.") }
            }
        }
    }

    /// The box with the fields comes by itself, picked or typed.
    @Test func thatAPasswordIsWantedIsReadAloud() async throws {
        try await showCard { window, model, heard in
            macs.adder.refusals = [.needsPassword, .needsPassword]
            model.picked = ControlRoomMacsFixture.mini
            await Views.expectSoon("\(heard.said)") { heard.said == ["Sign in to Mac mini"] }
            Views.click(try #require(Cards.stop("Studio", in: window)), in: window)
            await Views.expectSoon("\(heard.said)") { heard.said == ["Sign in to Mac mini", "Sign in to Studio"] }
        }
    }

    /// "This Mac" would be the one the card is on.
    @Test func noOneLoggedInNamesTheOtherMac() async throws {
        try await showCard { _, model, heard in
            macs.adder.refusals = [.nobodyLoggedIn]
            model.picked = ControlRoomMacsFixture.mini
            await Views.expectSoon("\(heard.said)") {
                heard.said == ["Workdeck's chats need someone logged in at Mac mini's screen (or automatic login)."]
            }
        }
    }

    @Test func aShortWindowKeepsTheButtons() async throws {
        let area = CGSize(width: 700, height: 560)
        try await showCard(area) { window, model, _ in
            macs.announce(["Mac mini", "Studio", "Mac Pro", "Office", "Mac Studio"])
            macs.adder.refusals = [.needsPassword, .noAnswer]
            model.picked = ControlRoomMacsFixture.mini
            await Views.expectSoon { Self.password(in: window) != nil }
            (model.user, model.password) = ("sam", "hunter2")
            #expect(await !model.add())
            await Views.expectSoon { Cards.stop(ControlRoomText.addMacTryAgain, in: window) != nil }
            await ControlRoomHosting.poll(timeout: .milliseconds(200)) { false }
            let card = try #require(Views.shownCardFrame(in: window))
            #expect(card.minY >= 59 && card.maxY <= area.height - 19 && card.width == 640, "\(card)")
            // The Macs scroll under the header; the box, the error and the buttons are whole.
            let scroll = try #require(window.contentView.flatMap { Views.views(NSScrollView.self, in: $0).first })
            #expect(try #require(scroll.documentView).frame.height > scroll.contentView.bounds.height + 40)
            #expect(scroll.contentView.bounds.height > 80)
            for view in [Self.password(in: window), Cards.stop(ControlRoomText.addMacTryAgain, in: window)] as [NSView?] {
                let frame = try #require(view).frameInContent
                #expect(card.contains(frame) && frame.minY > scroll.frameInContent.maxY)
            }
            let lines = try Cards.lines(inTheCardOf: window)
            #expect(try ControlRoomMacRowsTests.showsWarning(in: window))
            for text in ["Add a Mac", "Sign in to Mac mini", "Cancel"] {
                let isShown = lines.contains { $0.shows(text) }
                #expect(isShown, "no \(text): \(lines.map(\.text))")
            }
        }
    }
}

private extension NSView {
    /// The text field this is the editor of.
    var enclosingField: NSTextField? { sequence(first: self, next: \.superview).lazy.compactMap { $0 as? NSTextField }.first }
}
