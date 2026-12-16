import AppKit
import SwiftTerm
import Testing
@testable import Workdeck

@MainActor
struct ControlRoomTerminalTests {
    @Test func swiftTermDrawsFedText() {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 400, height: 200))
        view.feed(text: "hello grid")
        let text = String(data: view.getBufferAsData(), encoding: .utf8) ?? ""
        #expect(text.hasPrefix("hello grid"))
    }
}
