import AppKit
import Carbon.HIToolbox
import SwiftUI
import Testing
import Vision
@testable import Workdeck

/// The card a pane's × asks with (close dialog spec, artboard 0H): its words, its width, its keys and its colors. The
/// card in the window is tested in `ControlRoomGridViewsTests`.
@MainActor
struct ControlRoomCloseCardTests {
    private func chat(
        title: String? = "Review screen", status: SessionStatus = .working, isBlank: Bool = false, agent: AgentKind = .claudeCode
    ) -> ControlRoomTmuxChat {
        let since = fixedNow.addingTimeInterval(-22 * 60)
        return ControlRoomTmuxChat(
            sessionName: "s1", chat: FeedChat(sessionID: "s1", agent: agent, project: "Workdeck", account: nil), title: title,
            status: status, since: since, lastActivity: since, isBlank: isBlank
        )
    }

    private let question = ControlRoomCloseConfirmation(slot: 1, session: "s1", reason: .working)

    @Test func aQuestionsWordsNameItsChat() {
        let words = ControlRoomCloseCard.Words(.confirm(question, chat: chat()), now: fixedNow)
        #expect(words.title == "End this chat?")
        #expect(words.message == "The agent is working. Ending it stops the agent and closes its terminal.")
        // VoiceOver reads the message with the footnote, as the alert said it.
        #expect(words.spokenMessage == ControlRoomText.paneCloseMessage(.working))
        #expect(words.footnote == "You can continue it later, here or from Chats.")
        #expect(words.chat?.project == "Workdeck")
        #expect(words.chat?.title == "Review screen")
        #expect(words.chat?.state == "working 22 min")
        #expect(words.chat?.stateTint == .blue)
        #expect(words.confirm == "End Chat")
        #expect(words.cancel == "Cancel")
        #expect(words.isDestructive)
    }

    @Test func eachReasonHasItsMessage() {
        for reason: ControlRoomPaneClose.Reason in [.working, .waitingForYou, .draft, .unreadable, .sharedTerminal] {
            let asked = ControlRoomCloseConfirmation(slot: 0, session: "s1", reason: reason)
            let words = ControlRoomCloseCard.Words(.confirm(asked, chat: chat()), now: fixedNow)
            #expect(words.message == ControlRoomText.paneCloseCardMessage(reason))
            #expect(words.spokenMessage == ControlRoomText.paneCloseMessage(reason))
        }
    }

    /// A chat without a title is "new chat", in its state's color; a chat tmux no longer lists has no box.
    @Test func aChatWithoutATitleIsANewChatAndAnUnknownOneHasNoBox() {
        let waiting = ControlRoomCloseCard.Words(.confirm(question, chat: chat(title: nil, status: .waiting)), now: fixedNow)
        #expect(waiting.chat?.title == "new chat")
        #expect(waiting.chat?.state == "needs you")
        #expect(waiting.chat?.stateTint == .orange)
        let blank = ControlRoomCloseCard.Words(.confirm(question, chat: chat(isBlank: true)), now: fixedNow)
        #expect(blank.chat?.title == "new chat")
        let unknown = ControlRoomCloseCard.Words(.confirm(question, chat: nil), now: fixedNow)
        #expect(unknown.chat == nil)
        #expect(unknown.message == ControlRoomText.paneCloseCardMessage(.working))
        #expect(unknown.footnote == ControlRoomText.paneCloseFootnote)
    }

    /// Neither Control Room nor the Chats window continues a Codex chat: the card does not say so.
    @Test func aCodexChatsQuestionPromisesNoContinuing() throws {
        let content = ControlRoomCloseCard.Content.confirm(question, chat: chat(agent: .codex))
        let words = ControlRoomCloseCard.Words(content, now: fixedNow)
        #expect(words.message == ControlRoomText.paneCloseCardMessage(.working) && words.spokenMessage == words.message)
        #expect(words.footnote == nil && words.chat?.title == "Review screen" && words.confirm == "End Chat")
        // The rows stand as far apart without it.
        let claude = try drawn(.confirm(question, chat: chat()))
        let footnote = ControlRoomHosting.height(of: Text(verbatim: ControlRoomText.paneCloseFootnote).font(.system(size: 12)))
        #expect(abs(CGFloat(claude.height - (try drawn(content)).height) / 2 - footnote - ControlRoomCloseCardMetrics.rowSpacing) <= 1)
    }

    /// Why a chat did not go on, and which one: its project and title in the same box, without a state.
    @Test func aChatThatDidNotGoOnIsNamed() throws {
        let failure = ControlRoomContinueFailure(error: .notStarted, chat: PastChatName(project: "api-server", title: "Secret keys"))
        let words = ControlRoomCloseCard.Words(.notContinued(failure), now: fixedNow)
        #expect(words.title == "The chat could not be continued" && words.message == "The chat did not start in Workdeck's tmux.")
        #expect(words.chat?.project == "api-server" && words.chat?.title == "Secret keys" && words.chat?.state == "")
        #expect(words.confirm == "OK" && words.cancel == nil && words.footnote == nil)
        for described in ["\(words)", String(reflecting: words), "\(ControlRoomCloseCard.Content.notContinued(failure))"] {
            #expect(!described.contains("Secret"))
        }
        #expect(!Mirror(reflecting: words).children.contains { "\($0.value)".contains("Secret") })
        let lines = try drawnLines(.notContinued(failure))
        #expect(lines.contains("api-server › Secret keys"), "drawn: \(lines)")
        #expect(ControlRoomCloseCard.Words(.notContinued(ControlRoomContinueFailure(error: .notStarted, chat: nil)), now: fixedNow).chat == nil)
    }

    @Test func theFailureHasOneButtonAndNoBox() {
        let words = ControlRoomCloseCard.Words(.failed, now: fixedNow)
        #expect(words.title == "Workdeck could not end this chat.")
        #expect(words.message == nil && words.spokenMessage == nil)
        #expect(words.chat == nil)
        #expect(words.footnote == nil)
        #expect(words.confirm == "OK")
        #expect(words.cancel == nil)
        #expect(!words.isDestructive)
    }

    /// What the window shows: the question first, then a failure; nothing without either.
    @Test func theContentIsTheQuestionThenTheFailure() {
        let chats = ["s1": chat()]
        #expect(ControlRoomCloseCard.content(confirmation: nil, failed: false, chats: chats) == nil)
        #expect(ControlRoomCloseCard.content(confirmation: question, failed: false, chats: chats) == .confirm(question, chat: chat()))
        #expect(ControlRoomCloseCard.content(confirmation: question, failed: true, chats: chats) == .confirm(question, chat: chat()))
        #expect(ControlRoomCloseCard.content(confirmation: nil, failed: true, chats: chats) == .failed)
        let notContinued = ControlRoomContinueFailure(error: .notStarted, chat: nil)
        #expect(ControlRoomCloseCard.content(confirmation: nil, failed: true, notContinued: notContinued, chats: chats) == .failed)
        #expect(ControlRoomCloseCard.content(confirmation: nil, failed: false, notContinued: notContinued, chats: chats) == .notContinued(notContinued))
        let elsewhere = ControlRoomCloseConfirmation(slot: 0, session: "gone", reason: .unreadable)
        #expect(ControlRoomCloseCard.content(confirmation: elsewhere, failed: false, chats: chats) == .confirm(elsewhere, chat: nil))
    }

    /// Titles are display-only: the words' description and mirror leave the chat's title out.
    @Test func theWordsKeepTheTitleOutOfTheirDescription() {
        let words = ControlRoomCloseCard.Words(.confirm(question, chat: chat(title: "Secret plan")), now: fixedNow)
        #expect(words.chat?.title == "Secret plan")
        #expect(!String(describing: words).contains("Secret"))
        #expect(!String(reflecting: words).contains("Secret"))
        #expect(!Mirror(reflecting: words).children.contains { "\($0.value)".contains("Secret") })
        let content = ControlRoomCloseCard.Content.confirm(question, chat: chat(title: "Secret plan"))
        #expect(!String(describing: content).contains("Secret"))
        #expect(!String(reflecting: content).contains("Secret"))
    }

    /// 0H: 560 pt, never wider than the area it lies over less 40 pt.
    @Test func theCardIs560WideAtMostTheAreaLess40() {
        #expect(ControlRoomCloseCardMetrics.width(in: 1000) == 560)
        #expect(ControlRoomCloseCardMetrics.width(in: 600) == 560)
        #expect(ControlRoomCloseCardMetrics.width(in: 580) == 540)
        #expect(ControlRoomCloseCardMetrics.width(in: 30) == 0)
        #expect(ControlRoomCloseCardMetrics.top == 60)
    }

    /// Return (and the keypad's Enter) ends, Esc cancels, by key on every layout; held with ⌘, ⌥ or ⌃ neither, nor any
    /// other key.
    @Test func returnConfirmsAndEscCancels() {
        func answer(_ code: Int, _ modifiers: NSEvent.ModifierFlags = []) -> ControlRoomCardAnswer? {
            ControlRoomCardAnswer.matching(keyCode: UInt16(code), modifiers: modifiers)
        }
        #expect(answer(kVK_Return) == .confirm)
        #expect(answer(kVK_ANSI_KeypadEnter, [.numericPad]) == .confirm)
        #expect(answer(kVK_Return, [.capsLock]) == .confirm)
        #expect(answer(kVK_Return, .shift) == .confirm)
        #expect(answer(kVK_Escape) == .cancel)
        #expect(answer(kVK_Return, .command) == nil)
        #expect(answer(kVK_Return, .option) == nil)
        #expect(answer(kVK_Escape, .control) == nil)
        #expect(answer(kVK_ANSI_A) == nil)
        #expect(answer(kVK_ANSI_Z, .option) == nil)
        #expect(answer(kVK_Space) == nil)
    }

    /// 0H's colors on a dark window; the system's on a light one.
    @Test func theCardsColorsAre0HsOnADarkWindowAndTheSystemsOnALightOne() throws {
        let dark = try #require(NSAppearance(named: .darkAqua))
        let light = try #require(NSAppearance(named: .aqua))
        struct Unresolved: Error {}
        func resolved(_ color: NSColor, in appearance: NSAppearance) throws -> NSColor {
            var result: NSColor?
            appearance.performAsCurrentDrawingAppearance { result = color.usingColorSpace(.sRGB) }
            guard let result else { throw Unresolved() }
            return result
        }
        func hex(_ color: NSColor, in appearance: NSAppearance) throws -> String {
            let srgb = try resolved(color, in: appearance)
            let parts = [srgb.redComponent, srgb.greenComponent, srgb.blueComponent].map { Int(($0 * 255).rounded()) }
            return parts.map { String(format: "%02X", $0) }.joined()
        }
        typealias Metrics = ControlRoomCloseCardMetrics
        // The buttons are the shell's, for every card.
        typealias Shell = ControlRoomDialogCardMetrics
        #expect(try hex(Metrics.background, in: dark) == "1F2025")
        #expect(try hex(Metrics.border, in: dark) == "48484E")
        #expect(try hex(Metrics.tile, in: dark) == "3A1E1E")
        #expect(try hex(Metrics.tileSymbol, in: dark) == "FF6961")
        #expect(try hex(Metrics.message, in: dark) == "C7C7CC")
        #expect(try hex(Metrics.box, in: dark) == "26272D")
        #expect(try hex(Metrics.footnote, in: dark) == "98989D")
        #expect(try hex(Shell.destructive, in: dark) == "C9342C")
        #expect(abs(try resolved(Shell.buttonFill, in: dark).alphaComponent - 0.10) < 0.001)
        #expect(abs(try resolved(Shell.buttonBorder, in: dark).alphaComponent - 0.14) < 0.001)
        for (color, system) in [
            (Metrics.background, NSColor.windowBackgroundColor), (Metrics.border, .separatorColor),
            (Metrics.message, .secondaryLabelColor), (Metrics.box, .quaternarySystemFill), (Shell.destructive, .systemRed),
            (Shell.text, .labelColor), (Shell.filledText, .white), (Shell.blue, .systemBlue),
        ] {
            let drawn = try resolved(color, in: light)
            let expected = try resolved(system, in: light)
            #expect(abs(drawn.redComponent - expected.redComponent) < 0.002)
            #expect(abs(drawn.greenComponent - expected.greenComponent) < 0.002)
            #expect(abs(drawn.blueComponent - expected.blueComponent) < 0.002)
            #expect(abs(drawn.alphaComponent - expected.alphaComponent) < 0.002)
        }
        // End Chat's title is white on its red in both appearances (the label color reads poorly on the red).
        #expect(try hex(Shell.filledText, in: dark) == "ECECEE")
        #expect(try hex(Shell.blue, in: dark) == "0A84FF")
        #expect(Metrics.cornerRadius == 16)
        #expect(Metrics.rowSpacing == 16)
        #expect(Metrics.tileSize == 36)
    }

    /// The words the card draws, read from its pixels: the offscreen accessibility tree is empty, so the card is drawn
    /// alone and its text recognized (Vision's text recognition, which reads it whole at twice the size). A question
    /// draws its title, its message, the chat it ends, the footnote and both buttons; the failure its title and OK.
    @Test func theCardDrawsItsWords() throws {
        let asked = ControlRoomCloseConfirmation(slot: 0, session: "s1", reason: .draft)
        let question = try drawnLines(.confirm(asked, chat: chat(title: "Review screen polish")))
        let joined = question.joined(separator: " ")
        #expect(question.contains("End this chat?"))
        #expect(joined.contains(ControlRoomText.paneCloseCardMessage(.draft)), "drawn: \(question)")
        #expect(question.contains("Workdeck › Review screen polish"), "drawn: \(question)")
        #expect(question.contains("working 22 min"))
        #expect(question.contains(ControlRoomText.paneCloseFootnote))
        #expect(question.contains("Cancel") && question.contains("End Chat"))
        #expect(!joined.contains("OK"))
        let failure = try drawnLines(.failed)
        #expect(failure == ["Workdeck could not end this chat.", "OK"], "drawn: \(failure)")
    }

    /// The card for `content` on a light window, twice its size.
    private func drawn(_ content: ControlRoomCloseCard.Content) throws -> CGImage {
        let card = ControlRoomCloseCard(content: content, now: fixedNow, onConfirm: {}, onCancel: {})
            .frame(width: ControlRoomCloseCardMetrics.width)
            .padding(40)
            .environment(\.colorScheme, .light)
        let renderer = ImageRenderer(content: card)
        renderer.scale = 2
        return try #require(renderer.cgImage)
    }

    /// The lines of text the card draws for `content`, top to bottom.
    private func drawnLines(_ content: ControlRoomCloseCard.Content) throws -> [String] {
        let image = try drawn(content)
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: image).perform([request])
        // The tile's initial is a letter on a colored square, not a line of text.
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.filter { $0.count > 1 }
    }
}
