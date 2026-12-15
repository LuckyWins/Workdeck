import AppKit
import SwiftUI

/// Opens SwiftUI windows from code outside views (a notch alert click); the menu bar label hands it the action.
/// An open asked for before the action arrives waits and runs when it does.
@MainActor
final class WindowOpener {
    static let shared = WindowOpener()

    private let activate: () -> Void
    private var perform: ((String) -> Void)?
    private var waiting: [String] = []

    init(activate: @escaping () -> Void = { NSApp.activate() }) {
        self.activate = activate
    }

    var openWindow: OpenWindowAction? {
        didSet { setPerform(openWindow.map { action in { action(id: $0) } }) }
    }

    /// The action as a closure; also what tests hand in.
    func setPerform(_ perform: ((String) -> Void)?) {
        self.perform = perform
        guard perform != nil else { return }
        let ids = waiting
        waiting = []
        for id in ids { open(id) }
    }

    func open(_ id: String) {
        guard let perform else {
            if !waiting.contains(id) { waiting.append(id) }
            return
        }
        perform(id)
        activate()
    }
}
