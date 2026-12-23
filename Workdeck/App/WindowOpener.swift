import AppKit
import SwiftUI

/// Opens SwiftUI windows, Settings too, from code outside views (a notch alert click); the menu bar label hands it the
/// actions.
/// An open asked for before the action arrives waits and runs when it does.
@MainActor
final class WindowOpener {
    static let shared = WindowOpener()
    /// Settings, whose scene has no ID.
    static let settings = "settings"

    private let activate: () -> Void
    private var perform: ((String) -> Void)?
    private var waiting: [String] = []

    init(activate: @escaping () -> Void = { NSApp.activate() }) {
        self.activate = activate
    }

    func setActions(openWindow: OpenWindowAction, openSettings: OpenSettingsAction) {
        setPerform { $0 == Self.settings ? openSettings() : openWindow(id: $0) }
    }

    /// The actions as one closure; also what tests hand in.
    func setPerform(_ perform: @escaping (String) -> Void) {
        self.perform = perform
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
