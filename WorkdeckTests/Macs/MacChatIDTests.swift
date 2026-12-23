import Testing
@testable import Workdeck

/// A chat's ID with its Mac (other Macs spec §6).
struct MacChatIDTests {
    @Test func anIDIsReadBack() throws {
        for name in ["0f6b1c2d-3e4f-4a5b-8c6d-7e8f9a0b1c2d", "chat-1-2", "a_b"] {
            let id = try #require(MacChatID.make(.mini, name))
            let read = try #require(MacChatID.split(id))
            #expect(read.mac == .mini && read.name == name)
            // What looks for a chat or a session on this Mac takes none of them.
            #expect(!TranscriptLocator.isSafe(id) && WorkdeckTmux.sessionName(forChat: id) == nil)
        }
    }

    @Test func aNameWithASlashIsRefused() {
        for name in ["a/b", "/", "../a", "", "a b", "a\n", "a:0.1", "a;b", "é"] {
            #expect(MacChatID.make(.mini, name) == nil, "\(name)")
            #expect(MacChatID.split("\(MacID.mini.text)/\(name)") == nil, "\(name)")
        }
    }

    @Test func aLocalNameIsNoMacs() {
        for id in ["chat-1", MacID.mini.text, "", "/chat-1", "mini/chat-1", "\(MacID.mini.text.uppercased())/chat-1"] {
            #expect(MacChatID.split(id) == nil, "\(id)")
        }
    }
}
