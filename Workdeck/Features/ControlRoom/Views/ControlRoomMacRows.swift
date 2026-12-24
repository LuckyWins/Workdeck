import SwiftUI

/// The other Macs as Control Room shows, adds and removes them; the app's own, or a test's.
struct ControlRoomMacs {
    let controller: MacsController
    let adding: AddMacSources
    /// Settings → Macs.
    let openMacsSettings: () -> Void
}

/// The list's last row, "Add a Mac": a short list leaves the rest of its height over it, so it stands at the window's bottom.
struct ControlRoomAddMacRow: View {
    let grid: ControlRoomGridController

    /// Where the row starts in the list, the list's height, and its own without the space over it.
    @State private var place = (top: CGFloat(0), list: CGFloat(0))
    @State private var height: CGFloat = 0

    private var space: CGFloat {
        max(ControlRoomListMetrics.macsSpacing, place.list - place.top - height - ControlRoomListMetrics.macsBottom)
    }

    var body: some View {
        VStack(spacing: 0) {
            ControlRoomListPlace { place = ($0, $1) }.frame(height: space)
            Button { grid.openAddMac() } label: {
                Text(verbatim: ControlRoomText.addMacLink)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Color(nsColor: ControlRoomChoiceMetrics.link))
            }
            .buttonStyle(ControlRoomMacRowStyle())
            .focusable(false)
            .onGeometryChange(for: CGFloat.self, of: \.size.height) { height = $0 }
        }
    }
}

/// A Mac over its chats, once another one is added (other Macs clarity spec §2, artboard 0X, B): its name, and at the end how many
/// chats it has, or wait, or its state; a click folds its chats, the dots under the pointer open its menu (artboard 0X‴).
struct ControlRoomMacHeading: View {
    let part: ControlRoomListPart
    /// `nil` for this Mac.
    let mac: OtherMacs.Seen?
    /// `nil` in tests that need no menu.
    let macs: ControlRoomMacs?
    let grid: ControlRoomGridController?
    var isFolded = false
    /// A click on it.
    var onFold: () -> Void = {}
    /// Given only by tests: the pointer never comes over a view offscreen.
    @State var isHovering = false
    @State private var motion = ControlRoomFoldMotion()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private typealias Words = ControlRoomText

    /// What the dots at its end and a right click offer.
    nonisolated enum Action: Equatable, Sendable {
        case tryNow, settings, rename, remove

        var title: String {
            switch self {
            case .tryNow: Words.macTryNow
            case .settings: Words.macSettings
            case .rename: Words.macRename
            case .remove: Words.macRemove
            }
        }
    }

    /// `nil` for this Mac, the only one whose Settings can be opened from here.
    nonisolated static func actions(for status: MacStatus?) -> [Action] {
        switch status {
        case nil: [.settings]
        case .connected: [.rename, .remove]
        case .connecting, .offline: [.tryNow, .rename, .remove]
        }
    }

    var body: some View {
        Button { motion.run(isAnimated: !reduceMotion, onFold) } label: { timedLabel }
            .buttonStyle(ControlRoomMacHeadingStyle(look: look, isHovered: isHovering))
            .focusable(false)
            .help(tooltip)
            .accessibilityValue(isFolded ? Words.macFolded : Words.macUnfolded)
            .accessibilityAddTraits(.isHeader)
            .overlay(alignment: .trailing) {
                if macs != nil {
                    // Always in its place, clear until the pointer is over the heading: its menu stays open when that leaves.
                    Menu { menuItems } label: {
                        Image(systemName: "ellipsis")
                    }
                    .menuStyle(.button)
                    .menuIndicator(.hidden)
                    .buttonStyle(ControlRoomMacDotsStyle(look: look, isShown: isHovering))
                    .focusable(false)
                    .fixedSize()
                    .padding(.trailing, 5)
                    .accessibilityLabel(Words.macOptions(mac?.name ?? Words.thisMac))
                }
            }
            .onHover { isHovering = $0 }
            .contextMenu { if macs != nil { menuItems } }
            .padding(.top, mac == nil ? ControlRoomListMetrics.thisMacSpacing : ControlRoomListMetrics.otherMacSpacing)
            .background(ControlRoomFoldAnchor(motion: motion))
    }

    private var menuItems: some View {
        ForEach(Self.actions(for: mac?.status), id: \.self) { action in
            Button(action.title) { perform(action) }
        }
    }

    /// The computer's own name.
    var tooltip: String { mac?.fullName ?? "" }

    /// A Mac that went offline yesterday says the day.
    private var timedLabel: some View {
        TimelineView(.everyMinute) { label(now: $0.date) }
    }

    private var look: ControlRoomMacHeadingLook { ControlRoomMacHeadingLook(mac?.status) }

    /// What it says at `now`.
    func label(now: Date) -> ControlRoomMacHeadingLabel {
        let waiting = part.chats.filter { $0.status == .waiting }.count
        // Away, or it has not said yet.
        let isState = mac.map { $0.state == nil } ?? false
        let note: String
        if let mac, isState {
            note = MacsText.state(mac.status, now: now)
        } else {
            note = waiting > 0 ? Words.waitCount(waiting) : Words.chatCount(part.chats.count)
        }
        return ControlRoomMacHeadingLabel(name: mac?.name ?? Words.thisMac, fullName: mac?.fullName, icon: mac?.icon ?? .display, note: note, look: look, isWaiting: waiting > 0, isState: isState,
                                          isFolded: isFolded, hasDots: macs != nil, showsDots: macs != nil && isHovering)
    }

    func perform(_ action: Action) {
        switch action {
        case .settings: macs?.openMacsSettings()
        case .tryNow: if let mac { macs?.controller.tryNow(mac.id) }
        case .rename: if let mac { _ = grid?.openRenameMac(mac.id) }
        case .remove: if let mac { _ = grid?.openRemoveMac(mac.id) }
        }
    }
}

/// A line of the list under a Mac's heading, with what to do about it at the end (other Macs clarity spec §3).
struct ControlRoomNoteRow: View {
    let text: String
    /// `nil`: there is nothing to press.
    var button: String?
    var action: () -> Void = {}

    var body: some View {
        HStack(spacing: 8) {
            Text(verbatim: text)
                .font(.system(size: 11.5))
                .lineSpacing(1.5)
                // A list's row is one line unless it says otherwise.
                .lineLimit(nil)
                .foregroundStyle(Color(nsColor: ControlRoomPickerMetrics.title))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let button {
                ControlRoomCardButton(title: button, isSmall: true, action: action)
            }
        }
        .padding(.vertical, 7)
        .padding(.horizontal, 8)
    }
}

/// Tells where its top is in the list it lies in, and how high the list's window is: SwiftUI's own scroll geometry counts the
/// rows by a guess until they are drawn.
struct ControlRoomListPlace: NSViewRepresentable {
    let onChange: (_ top: CGFloat, _ list: CGFloat) -> Void

    func makeNSView(context: Context) -> Probe { Probe() }

    func updateNSView(_ probe: Probe, context: Context) {
        probe.onChange = onChange
        probe.look()
    }

    final class Probe: NSView {
        var onChange: ((CGFloat, CGFloat) -> Void)?
        private var told: (CGFloat, CGFloat) = (0, 0)
        private weak var table: NSTableView?
        /// The list's row it is in, which moves as the rows over it come and go, with the table as high as it was.
        private weak var row: NSTableRowView?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            look()
        }

        /// The list may have it in another row by now.
        func look() {
            let views = sequence(first: self as NSView, next: \.superview)
            let table = window == nil ? nil : views.lazy.compactMap { $0 as? NSTableView }.first
            let row = window == nil ? nil : views.lazy.compactMap { $0 as? NSTableRowView }.first
            if table !== self.table || row !== self.row {
                NotificationCenter.default.removeObserver(self)
                (self.table, self.row) = (table, row)
                for view in [table, row, table?.enclosingScrollView].compactMap({ $0 as NSView? }) {
                    view.postsFrameChangedNotifications = true
                    NotificationCenter.default.addObserver(self, selector: #selector(tell), name: NSView.frameDidChangeNotification, object: view)
                }
            }
            tell()
        }

        override func layout() {
            super.layout()
            tell()
        }

        /// Not while the list lays out: the space over "Add a Mac" changes with it.
        @objc private func tell() {
            DispatchQueue.main.async { [weak self] in
                guard let self, let table, let scroll = table.enclosingScrollView else { return }
                let place = (convert(bounds, to: table).minY, scroll.frame.height - scroll.contentInsets.top - scroll.contentInsets.bottom)
                guard abs(place.0 - told.0) > 0.5 || abs(place.1 - told.1) > 0.5 else { return }
                told = place
                onChange?(place.0, place.1)
            }
        }
    }
}

/// "Add a Mac": padded 5 × 7, a soft fill under the pointer.
private struct ControlRoomMacRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Row(configuration: configuration) }

    private struct Row: View {
        let configuration: Configuration
        @State private var isHovered = false

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
            configuration.label
                .padding(.vertical, 5)
                .padding(.horizontal, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(shape.fill(Color(nsColor: isHovered || configuration.isPressed ? ControlRoomMacHeadingLook.hovered : .clear)))
                .contentShape(shape)
                .onHover { isHovered = $0 }
        }
    }
}

/// A heading's colors: this Mac gray, another blue, gray again while it is offline.
nonisolated enum ControlRoomMacHeadingLook: Equatable, Sendable {
    case here, there, offline

    init(_ status: MacStatus?) {
        self = switch status {
        case nil: .here
        case .connected, .connecting: .there
        case .offline: .offline
        }
    }

    /// White 7 %; black 5 %.
    static let hovered = gray(dark: 0.07, light: 0.05)

    /// White 10 %; black 8 %.
    static let dots = gray(dark: 0.10, light: 0.08)

    /// `#C7C7CC`, `#8FE0FF`, `#98989D`.
    var text: NSColor {
        switch self {
        case .here: ControlRoomPickerMetrics.title
        case .there: ControlRoomMacBadge.text
        case .offline: ControlRoomDialogCardMetrics.note
        }
    }

    /// White 6 %, the notch's blue 13 %, white 4 %.
    var fill: NSColor {
        switch self {
        case .here: Self.gray(dark: 0.06, light: 0.05)
        case .there: ControlRoomMacBadge.tint(dark: 0.13, light: 0.11)
        case .offline: Self.gray(dark: 0.04, light: 0.03)
        }
    }

    private static func gray(dark: CGFloat, light: CGFloat) -> NSColor {
        NSColor(name: nil) { appearance in
            ControlRoomPaneMetrics.isDark(appearance) ? NSColor(white: 1, alpha: dark) : NSColor(white: 0, alpha: light)
        }
    }
}

/// The heading's bar: padded 6 × 8, lighter under the pointer.
private struct ControlRoomMacHeadingStyle: ButtonStyle {
    let look: ControlRoomMacHeadingLook
    let isHovered: Bool

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        configuration.label
            .padding(.vertical, 6)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(shape.fill(Color(nsColor: isHovered || configuration.isPressed ? ControlRoomMacHeadingLook.hovered : .clear)))
            .background(shape.fill(Color(nsColor: look.fill)))
            .contentShape(shape)
    }
}

/// The three dots at the heading's end: 24 × 20, on a fill of their own.
private struct ControlRoomMacDotsStyle: ButtonStyle {
    let look: ControlRoomMacHeadingLook
    let isShown: Bool

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        configuration.label
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(isShown || configuration.isPressed ? Color(nsColor: look.text) : .clear)
            .frame(width: ControlRoomMacHeadingLabel.dotsWidth, height: 20)
            .background(shape.fill(isShown || configuration.isPressed ? Color(nsColor: ControlRoomMacHeadingLook.dots) : .clear))
            .contentShape(shape)
    }
}

/// What a heading says: whether it is folded, a small Mac, the name and, at the end or under a name it does not fit beside, how many chats the Mac has
/// or its state.
struct ControlRoomMacHeadingLabel: View {
    let name: String
    /// The computer's own, for VoiceOver; `nil` for this Mac.
    var fullName: String?
    /// This Mac keeps the display.
    var icon = MacIcon.display
    let note: String
    let look: ControlRoomMacHeadingLook
    /// A chat there waits for you: the note is orange.
    var isWaiting = false
    /// The note is the Mac's state, which is gray, and no count.
    var isState = false
    var isFolded = false
    /// There is a menu at its end; `showsDots` while the pointer is over it: the dots take the note's place there, but not that of one
    /// under the name, which keeps clear of them.
    var hasDots = false
    var showsDots = false

    static let dotsWidth: CGFloat = 24

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// "mini, Mac mini — sam.rivers, 2 chats", "This Mac, 5 chats".
    var spoken: String {
        "\(ControlRoomMacBadge.spoken(name, fullName ?? name)), \(note)"
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                chevron
                glyph
                title
                Spacer(minLength: 0)
                state.opacity(showsDots ? 0 : 1)
            }
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                chevron
                glyph
                VStack(alignment: .leading, spacing: 1) {
                    title
                    state.fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: hasDots ? Self.dotsWidth : 0)
            }
        }
        .foregroundStyle(Color(nsColor: look.text))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
    }

    private var chevron: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 8.5, weight: .bold))
            .rotationEffect(.degrees(isFolded ? 0 : 90))
            .animation(ControlRoomMotion(reduceMotion: reduceMotion).change, value: isFolded)
            .frame(width: 8)
            .opacity(0.8)
    }

    private var glyph: some View {
        Image(systemName: icon.symbol).font(.system(size: 10.5, weight: .semibold))
    }

    private var title: some View {
        Text(verbatim: name)
            .font(.system(size: 12.5, weight: .bold))
            .lineLimit(1)
    }

    private var state: some View {
        Text(verbatim: note)
            .font(.system(size: 11))
            .foregroundStyle(isWaiting ? ControlRoomTint.orange.textStyle : AnyShapeStyle(Color(nsColor: isState ? ControlRoomDialogCardMetrics.note : look.text).opacity(0.95)))
            // A menu's label is one line unless it says otherwise.
            .lineLimit(nil)
    }
}

/// Between the last other Mac's avatars and those of this Mac's ended chats, in the collapsed list.
struct ControlRoomRailEndedLine: View {
    var body: some View {
        Rectangle()
            .fill(Color(nsColor: .separatorColor))
            .frame(width: 36, height: 1)
            .padding(.top, 12)
            .padding(.bottom, 4)
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(ControlRoomText.ended)
            .accessibilityAddTraits(.isHeader)
    }
}

/// Another Mac's short name over its avatars in the collapsed list, smaller where it is long.
struct ControlRoomRailMacName: View {
    let name: String
    let fullName: String

    /// Past an avatar's row on both sides: a long name needs the rail's whole width.
    private static let reach: CGFloat = 10

    var body: some View {
        Text(verbatim: name)
            .font(.system(size: 10.5, weight: .bold))
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .foregroundStyle(ControlRoomTint.otherMac.textStyle)
            .padding(.horizontal, 4)
            .frame(minWidth: 36, minHeight: 18, maxHeight: 18)
            .background(Color(nsColor: ControlRoomMacBadge.fill), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .frame(maxWidth: .infinity)
            .padding(.horizontal, -Self.reach)
            .padding(.top, 12)
            .help(fullName)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(ControlRoomMacBadge.spoken(name, fullName))
            .accessibilityAddTraits(.isHeader)
    }
}
