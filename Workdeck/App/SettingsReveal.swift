import SwiftUI

/// Scrolls Settings, one long form, to a place once it is asked for from outside it: the session hooks' row, Claude Code's or
/// Codex's, with the review under it or in the section's footer the reason there is none, or the Macs. Settings may be open
/// already or open with it. What Settings' own buttons open is in view.
struct SettingsReveal: ViewModifier {
    static let hooks = "session hooks"
    static let codexHooks = "codex session hooks"
    static let macs = "macs"

    struct Place {
        /// Its `id` in the form.
        let row: String
        let isAsked: Bool
        /// Settings shows it now.
        let shown: () -> Void
    }

    let places: [Place]

    func body(content: Content) -> some View {
        ScrollViewReader { form in
            content.onChange(of: places.first(where: \.isAsked)?.row, initial: true) { _, row in
                guard let place = places.first(where: { $0.row == row }) else { return }
                // A little under the top, so the section's header shows too.
                form.scrollTo(place.row, anchor: UnitPoint(x: 0.5, y: 0.1))
                place.shown()
            }
        }
    }
}
