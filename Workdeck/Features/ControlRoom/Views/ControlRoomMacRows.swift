import SwiftUI

/// The other Macs as Control Room shows, adds and removes them; the app's own, or a test's.
struct ControlRoomMacs {
    let controller: MacsController
    let adding: AddMacSources
    /// Settings → Macs.
    let openMacsSettings: () -> Void
}

/// The list's last section (other Macs spec §6, artboards 0P and 0Q): this Mac and the others, each with a dot, how many
/// chats it has, or wait, or its state, and a menu on a click; + adds one. Without other Macs it is only "Add a Mac…".
struct ControlRoomMacRows: View {
    let macs: ControlRoomMacs
    let grid: ControlRoomGridController
    /// This Mac's live chats, and how many of them wait.
    let chats: Int
    var waiting = 0

    @Environment(\.controlRoomNewChatSystem) private var system
    /// Where the section starts in the list, the list's height, and its own without the space over it.
    @State private var place = (top: CGFloat(0), list: CGFloat(0))
    @State private var height: CGFloat = 0

    private typealias Words = ControlRoomText

    /// What a click on a Mac offers.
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

    /// A short list leaves the rest of its height over the section, which then stands at the window's bottom.
    private var space: CGFloat {
        max(ControlRoomListMetrics.macsSpacing, place.list - place.top - height - ControlRoomListMetrics.macsBottom)
    }

    var body: some View {
        VStack(spacing: 0) {
            ControlRoomListPlace { place = ($0, $1) }.frame(height: space)
            section.onGeometryChange(for: CGFloat.self, of: \.size.height) { height = $0 }
        }
    }

    private var section: some View {
        let others = macs.controller.macs
        return VStack(alignment: .leading, spacing: 2) {
            if others.isEmpty {
                Button { grid.openAddMac() } label: {
                    Text(verbatim: Words.addMacLink)
                        .font(.system(size: 12.5))
                        .foregroundStyle(Color(nsColor: ControlRoomChoiceMetrics.link))
                }
                .buttonStyle(ControlRoomMacRowStyle())
            } else {
                header
                row(system.macName(), status: nil)
                ForEach(others) { mac in row(mac.name, fullName: mac.fullName, status: mac.status, id: mac.id) }
            }
        }
        .focusable(false)
    }

    private var header: some View {
        HStack(spacing: 0) {
            ControlRoomNewChatCaption(title: Words.macs)
            Spacer(minLength: 4)
            Button { grid.openAddMac() } label: {
                Text(verbatim: "+")
                    .font(.system(size: 15))
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(ControlRoomHeaderButtonStyle(base: Color(nsColor: ControlRoomPickerMetrics.title)))
            .help(Words.addMac)
            .accessibilityLabel(Words.addMac)
        }
        .padding(.leading, 6)
        // The glyph ends 8 pt before the rows do.
        .padding(.trailing, 4)
        .padding(.bottom, 2)
    }

    private func row(_ name: String, fullName: String? = nil, status: MacStatus?, id: MacID? = nil) -> some View {
        Menu {
            ForEach(Self.actions(for: status), id: \.self) { action in
                Button(action.title) { perform(action, on: id) }
            }
        } label: {
            // A Mac that went offline yesterday says the day.
            TimelineView(.everyMinute) { time in
                macRow(name, fullName: fullName, status: status, id: id, now: time.date)
            }
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(ControlRoomMacRowStyle())
        .help(fullName ?? "")
    }

    /// A row as it is at `now`.
    func macRow(_ name: String, fullName: String? = nil, status: MacStatus?, id: MacID?, now: Date) -> ControlRoomMacRow {
        var counts: (chats: Int, waiting: Int)? = (chats, waiting)
        if let status {
            counts = nil
            if let id, case .connected = status { counts = macs.controller.others.counts(on: id) }
        }
        let waiting = counts?.waiting ?? 0
        let note = waiting > 0 ? Words.waitCount(waiting) : counts.map { Words.chatCount($0.chats) } ?? status.map { MacsText.state($0, now: now) } ?? ""
        return ControlRoomMacRow(name: name, fullName: fullName, note: note, status: status, isWaiting: waiting > 0)
    }

    func perform(_ action: Action, on id: MacID?) {
        switch action {
        case .settings: macs.openMacsSettings()
        case .tryNow: id.map(macs.controller.tryNow)
        case .rename: id.map { _ = grid.openRenameMac($0) }
        case .remove: id.map { _ = grid.openRemoveMac($0) }
        }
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

        /// Not while the list lays out: the space over the section changes with it.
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

/// The section's row: padded 5 × 7, a soft fill under the pointer.
private struct ControlRoomMacRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Row(configuration: configuration) }

    private struct Row: View {
        /// White 7 %; black 5 %.
        static let hovered = NSColor(name: nil) { appearance in
            ControlRoomPaneMetrics.isDark(appearance) ? NSColor(white: 1, alpha: 0.07) : NSColor(white: 0, alpha: 0.05)
        }

        let configuration: Configuration
        @State private var isHovered = false

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
            configuration.label
                .padding(.vertical, 5)
                .padding(.horizontal, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(shape.fill(Color(nsColor: isHovered || configuration.isPressed ? Self.hovered : .clear)))
                .contentShape(shape)
                .onHover { isHovered = $0 }
        }
    }
}

/// A Mac of the section: its dot, its name and, at the end or under a name it does not fit beside, how many chats it has or
/// its state.
struct ControlRoomMacRow: View {
    let name: String
    /// The computer's own, for VoiceOver.
    var fullName: String?
    let note: String
    /// `nil` for this Mac.
    let status: MacStatus?
    /// A chat there waits for you: the note and the dot are orange.
    var isWaiting = false

    /// The dot of a Mac that is there; the offline one's ring: `#8E8E93`, the secondary label color.
    static let dot = ControlRoomWelcomeCardMetrics.runs
    static let offlineRing = ControlRoomDialogCardMetrics.color(0x8E, 0x8E, 0x93, light: .secondaryLabelColor)
    static let dotSize: CGFloat = 8

    /// "mini, Mac mini — sam.rivers, offline · 18:04", "MacBook Pro, this Mac, 5 chats".
    var spoken: String {
        ([name] + [fullName].compactMap { $0 == name ? nil : $0 } + (status == nil ? ["this Mac"] : []) + [note]).joined(separator: ", ")
    }

    private var isOffline: Bool {
        if case .offline = status { true } else { false }
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                mark
                title
                Spacer(minLength: 0)
                state
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                mark
                VStack(alignment: .leading, spacing: 1) {
                    title
                    state.fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
    }

    private var title: some View {
        Text(verbatim: name)
            .font(.system(size: 12.5))
            .foregroundStyle(isOffline ? AnyShapeStyle(Color(nsColor: ControlRoomDialogCardMetrics.note)) : AnyShapeStyle(.primary))
            .lineLimit(1)
    }

    private var state: some View {
        Text(verbatim: note)
            .font(.system(size: 11))
            .foregroundStyle(isWaiting ? ControlRoomTint.orange.textStyle : AnyShapeStyle(Color(nsColor: ControlRoomDialogCardMetrics.note)))
            // A menu's label is one line unless it says otherwise.
            .lineLimit(nil)
    }

    private var mark: some View {
        Group {
            switch status {
            case nil, .connected: Circle().fill(isWaiting ? ControlRoomTint.orange.style : AnyShapeStyle(Color(nsColor: Self.dot)))
            case .connecting: Circle().strokeBorder(ControlRoomTint.blue.style, lineWidth: 1.5)
            case .offline: Circle().strokeBorder(Color(nsColor: Self.offlineRing), lineWidth: 1.5)
            }
        }
        .frame(width: Self.dotSize, height: Self.dotSize)
        // Its middle at the middle of the name's capitals.
        .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4.4 }
    }
}
