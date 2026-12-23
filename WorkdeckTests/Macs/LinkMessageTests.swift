import Foundation
import Testing
@testable import Workdeck

/// What two Workdecks say to each other, line by line (other Macs spec §4).
struct LinkMessageTests {
    private let id = MacID("0b7c3f1e-52d4-4c1a-9f6e-2a8d7b1c4e50")!
    private let key = SSHKeyPair(seed: Data(0..<32))!.publicKey

    private var hello: MacHello {
        MacHello(id: id, name: "Mac mini", user: "sam", model: "Mac16,10", chip: "M5 Pro", version: "1.5.0", oldest: 1, newest: 1,
                 addresses: ["mac-mini.local"], hostKeys: [key])
    }

    private var messages: [LinkMessage] {
        [.hello(hello), .alive, .unknown,
         .state(MacState(chats: [.made()], hasTmux: true, hasClaudeHooks: true, hasCodexHooks: false)),
         .ask(id: "1", .pair(MacPairRequest(id: id, name: "MacBook Pro", key: key))), .ask(id: "2", .forget), .ask(id: "3", .unknown),
         .answer(id: "1", .done), .answer(id: "2", .failed("No room")), .answer(id: "3", .unknownRequest)]
            + [.notInstalled, .notRunning, .nobodyLoggedIn, .notPaired, .invitationEnded, .remoteLoginOff, .tooMany, .failed]
            .map(LinkMessage.refused)
    }

    private func read(_ line: String) -> LinkMessage? { LinkMessage(line: Data(line.utf8)) }

    @Test func everyMessageComesBack() {
        for message in messages {
            #expect(LinkMessage(line: message.line) == message)
            #expect(!message.line.contains(UInt8(ascii: "\n")))
        }
        // As the shell there prints it when it finds no Workdeck.
        #expect(read(#"{"type":"refused","reason":"not-installed"}"#) == .refused(.notInstalled))
    }

    @Test func aNewerTypeIsUnknownNotAnError() {
        #expect(read(#"{"type":"weather","chats":[]}"#) == .unknown)
        #expect(read(#"{"type":"ask","id":"7","request":{"type":"words","chat":"c1"}}"#) == .ask(id: "7", .unknown))
        #expect(read(#"{"type":"refused","reason":"on-fire"}"#) == .refused(.failed))
        for line in ["", "zsh: command not found", "[]", "{}", #"{"type":7}"#, #"{"type":"hello"}"#,
                     #"{"type":"ask","request":{"type":"forget"}}"#] {
            #expect(read(line) == nil, "\(line)")
        }
    }

    @Test func aStrangersRequestIsChecked() {
        func pair(_ name: String, id: String, key: String) -> LinkMessage? {
            read(#"{"type":"ask","id":"1","request":{"type":"pair","pair":{"id":"\#(id)","name":"\#(name)","key":"\#(key)"}}}"#)
        }
        #expect(pair(#"Mac\u001b[31m\nBook"#, id: id.text, key: key.line)
            == .ask(id: "1", .pair(MacPairRequest(id: id, name: "Mac[31mBook", key: key))))
        #expect(pair("MacBook", id: "x; id", key: key.line) == nil)
        #expect(pair("MacBook", id: id.text, key: "ssh-ed25519 x") == nil)
    }

    @Test func descriptionsGiveTheTypeOnly() {
        let pair = MacPairRequest(id: id, name: "MacBook Pro", key: key)
        let said: [(any CustomReflectable, String)] = [
            (LinkMessage.hello(hello), "hello"), (LinkMessage.ask(id: "77", .pair(pair)), "ask"), (LinkRequest.pair(pair), "pair"),
            (pair, "pair"), (LinkMessage.answer(id: "77", .failed("No room")), "answer"), (LinkAnswer.failed("No room"), "failed"),
            (LinkMessage.refused(.notPaired), "refused"),
        ]
        for (value, type) in said {
            #expect("\(value)" == type)
            #expect(String(reflecting: value) == type)
            var dumped = ""
            dump(value, to: &dumped)
            for secret in [id.text, "Mac", "sam", key.line, "77", "No room"] {
                #expect(!dumped.replacing("MacPairRequest", with: "").contains(secret), "\(dumped)")
            }
        }
    }
}
