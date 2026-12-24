import AppKit
import SwiftUI

/// The composer's shapes and colors: artboard 0's field and 0K's `@` picker on a dark window; on a light one, a text
/// field's and a popover's.
nonisolated enum ControlRoomComposerMetrics {
    /// The `↑` button (artboard 0's chip with the arrow); the field's one line is as tall.
    static let buttonSize = CGSize(width: 30, height: 22)
    /// Around the pill: 8 pt over it, 10 pt at its sides and under it.
    static let outerTop: CGFloat = 8
    static let outerSides: CGFloat = 10
    static let outerBottom: CGFloat = 10
    /// Inside the pill: 6 pt over and under, 13 pt before the text, 7 pt after `↑`.
    static let innerVertical: CGFloat = 6
    static let innerLeading: CGFloat = 13
    static let innerTrailing: CGFloat = 7
    /// A one-line pill is a capsule; taller, its corners keep this radius.
    static let cornerRadius: CGFloat = 17
    /// The field's line while it is off.
    static let offOpacity: CGFloat = 0.55
    /// The picker's lines: as tall, the most shown before it scrolls.
    static let pickerRowHeight: CGFloat = 40
    static let pickerRowSpacing: CGFloat = 2
    static let pickerVisibleRows: CGFloat = 6.5
    static let pickerPadding: CGFloat = 5
    static let pickerRadius: CGFloat = 10
    static let pickerTileSize: CGFloat = 20
    /// Another Mac's badge over its lines: a rule over it, unless it is the picker's first.
    static let pickerMacHeight: CGFloat = 27
    static let pickerMacGap: CGFloat = 4
    /// A chip at most this wide; its name is cut.
    static let chipMaxWidth: CGFloat = 180

    /// The pill and the picker: `#2A2B31`; white, as a text field on a light window.
    static let fill = NSColor(name: nil) { appearance in
        isDark(appearance) ? rgb(0x2A, 0x2B, 0x31) : .white
    }
    /// Their line: `#3F4047`; black 14 %.
    static let border = NSColor(name: nil) { appearance in
        isDark(appearance) ? rgb(0x3F, 0x40, 0x47) : NSColor(white: 0, alpha: 0.14)
    }
    /// `↑` while it is off: `#3A3B42`; black 8 %.
    static let sendOff = NSColor(name: nil) { appearance in
        isDark(appearance) ? rgb(0x3A, 0x3B, 0x42) : NSColor(white: 0, alpha: 0.08)
    }
    /// A chip: white 8 % with a line of 16 %; black 5 % and 12 %.
    static let chipFill = NSColor(name: nil) { appearance in
        isDark(appearance) ? NSColor(white: 1, alpha: 0.08) : NSColor(white: 0, alpha: 0.05)
    }
    static let chipBorder = NSColor(name: nil) { appearance in
        isDark(appearance) ? NSColor(white: 1, alpha: 0.16) : NSColor(white: 0, alpha: 0.12)
    }
    /// The picker's line Return picks: white 9 %; black 6 % (the list's neutral pick, whatever the accent).
    static let highlight = NSColor(name: nil) { appearance in
        isDark(appearance) ? NSColor(white: 1, alpha: 0.09) : NSColor(white: 0, alpha: 0.06)
    }
    /// Another Mac's lines, which nothing picks: `#A6A6AB`; the same weight on white.
    static let otherText = NSColor(name: nil) { appearance in
        isDark(appearance) ? rgb(0xA6, 0xA6, 0xAB) : rgb(0x6A, 0x6A, 0x70)
    }
    /// `@all`'s tile, and another Mac's chats': `#3A3B42`; the system gray.
    static let allTile = NSColor(name: nil) { appearance in
        isDark(appearance) ? rgb(0x3A, 0x3B, 0x42) : .systemGray
    }

    private static func isDark(_ appearance: NSAppearance) -> Bool {
        ControlRoomPaneMetrics.isDark(appearance)
    }

    private static func rgb(_ red: Int, _ green: Int, _ blue: Int) -> NSColor {
        ControlRoomPaneMetrics.rgb(red, green, blue)
    }
}

/// Opens another Mac's chat from the `@` picker, by its ID; `nil` where no grid can show it.
struct ControlRoomOpenOther {
    let open: (String) -> Void
}

extension EnvironmentValues {
    @Entry var controlRoomOpenOther: ControlRoomOpenOther? = nil
}

/// The message field at the foot of the chat panel (part 3 spec §3; artboard 0's pill with `↑`, 0K's picker and
/// states). In a chat's feed it writes to that chat; in Everyone to the chips `@` picks. Enter sends, ⇧Enter starts a new
/// line, the field grows to five lines and then scrolls; while the picker shows, ↑↓ move, Return picks, Esc closes; ⌫ at
/// the start removes the last chip. It takes the keyboard only when clicked or after `3 · No`, so a click or ↑↓ in
/// the list never moves the keyboard; the window's shortcuts come first (`ControlRoomWindowKeys`, the key equivalents).
/// The drafts live in the controller's `composer` while the window is open: the view keeps only the caret.
struct ControlRoomComposer: View {
    let controller: ControlRoomController
    /// Another Mac's chat whose row is drawn as under the pointer from the start: for tests, which no real pointer reaches.
    var hoveredOther: String?

    @Environment(\.controlRoomOpenOther) private var openOther
    @State private var caret = 0
    @State private var isFocused = false
    /// What an input method composes in the field, not confirmed yet: content for the placeholder, the height and `↑`.
    @State private var composing = ""
    @State private var handle = ControlRoomComposerHandle()

    var body: some View {
        let feed = controller.composerFeed
        let chats = controller.composerChats
        let model = controller.composer
        let field = controller.composerField(in: feed, composing: composing)
        let text = field.isEnabled ? model.text(in: feed) : ""
        // Only while the field has the keyboard: a click elsewhere (a pane, the list) closes it.
        let picker = isFocused ? controller.composerPicker(in: feed, caret: caret) : nil
        let addresses = model.addresses(in: feed)
        pill(feed: feed, field: field, text: text, addresses: addresses, chats: chats)
            .padding(.top, ControlRoomComposerMetrics.outerTop)
            .padding(.horizontal, ControlRoomComposerMetrics.outerSides)
            .padding(.bottom, ControlRoomComposerMetrics.outerBottom)
            .background(.bar)
            // 0K: the picker stands on the composer's top edge, over the feed, as wide as the field. Its height is
            // known from its lines, so it is moved up by as much (an offset moves where it is clicked too).
            .overlay(alignment: .top) {
                if let picker {
                    let height = ControlRoomComposerPicker.height(of: picker)
                    ControlRoomComposerPicker(
                        picker: picker, hoveredOther: hoveredOther, onPick: { handle.pick($0) },
                        onOpen: openOther.map { opener in { openThere($0, with: opener) } }
                    )
                        .frame(height: height)
                        .padding(.horizontal, ControlRoomComposerMetrics.outerSides)
                        .offset(y: -height)
                }
            }
    }

    /// Open on another Mac's line: the pane it goes to gets the keyboard, and what was typed stays as it is.
    private func openThere(_ id: String, with opener: ControlRoomOpenOther) {
        controller.composer.closePicker(in: controller.composerFeed, caret: caret)
        opener.open(id)
    }

    private func pill(
        feed: ComposerFeed, field: ComposerField, text: String, addresses: [ComposerAddress], chats: [ComposerChat]
    ) -> some View {
        // Circular, so one line is a true capsule.
        let shape = RoundedRectangle(cornerRadius: ControlRoomComposerMetrics.cornerRadius, style: .circular)
        return HStack(alignment: .bottom, spacing: 8) {
            ControlRoomComposerFlow(lineHeight: ControlRoomComposerText.lineHeight) {
                ForEach(addresses, id: \.self) { address in
                    let name = chipName(address, chats: chats)
                    ControlRoomComposerChip(name: name) {
                        controller.composer.remove(address, in: feed)
                    }
                }
                textView(feed: feed, field: field, text: text)
                    .overlay(alignment: .topLeading) {
                        if text.isEmpty && composing.isEmpty {
                            Text(verbatim: field.placeholder)
                                .font(.system(size: ControlRoomComposerText.font.pointSize))
                                .foregroundStyle(Color(nsColor: .placeholderTextColor))
                                .lineLimit(1)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }
            }
            .frame(minHeight: ControlRoomComposerMetrics.buttonSize.height)
            sendButton(field)
        }
        .padding(.leading, ControlRoomComposerMetrics.innerLeading)
        .padding(.trailing, ControlRoomComposerMetrics.innerTrailing)
        .padding(.vertical, ControlRoomComposerMetrics.innerVertical)
        .background {
            shape.fill(Color(nsColor: ControlRoomComposerMetrics.fill))
            shape.strokeBorder(isFocused && field.isEnabled ? Color.accentColor : Color(nsColor: ControlRoomComposerMetrics.border), lineWidth: 1)
        }
        // Artboard 0K's focus: a 3 pt ring of the accent at a quarter around the line.
        .background {
            if isFocused && field.isEnabled {
                shape.inset(by: -2.5).stroke(Color.accentColor.opacity(0.25), lineWidth: 3)
            }
        }
        .opacity(field.isEnabled ? 1 : ControlRoomComposerMetrics.offOpacity)
    }

    private func textView(feed: ComposerFeed, field: ComposerField, text: String) -> some View {
        let controller = controller
        return ControlRoomComposerText(
            feed: feed,
            text: text,
            composing: composing,
            isEnabled: field.isEnabled,
            placeholder: field.placeholder,
            focusTurn: controller.composer.focusTurn,
            handle: handle,
            shownText: { controller.composerField(in: feed).isEnabled ? controller.composer.text(in: feed) : "" },
            onEdit: { text, caret in controller.composer.edit(text, caret: caret, in: feed) },
            onCaret: { caret = $0 },
            onKey: { key, caret in Self.handle(key, caret: caret, feed: feed, controller: controller) },
            onPick: { address, caret in
                controller.composer.pick(address, in: feed, caret: caret, chats: controller.composerChats, others: controller.composerOthers)
            },
            onSubmit: { controller.submitComposer() },
            onComposing: { if composing != $0 { composing = $0 } },
            onFocus: { isFocused = $0 }
        )
    }

    private func sendButton(_ field: ComposerField) -> some View {
        Button {
            // Through the field: a composition under way is confirmed first, as Return does.
            handle.submit { controller.submitComposer() }
        } label: {
            Image(systemName: "arrow.up")
                .font(.system(size: 11.5, weight: .bold))
                .foregroundStyle(field.canSend ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary))
                .frame(width: ControlRoomComposerMetrics.buttonSize.width, height: ControlRoomComposerMetrics.buttonSize.height)
                .background(Capsule(style: .continuous).fill(field.canSend ? Color.blue : Color(nsColor: ControlRoomComposerMetrics.sendOff)))
                .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .focusable(false)
        .disabled(!field.canSend)
        .accessibilityLabel(ControlRoomText.send)
        .accessibilityHint(field.help.map { Text(verbatim: $0) } ?? Text(verbatim: ""))
        // Over the button, so a disabled one still says why.
        .overlay {
            if let help = field.help {
                Color.clear
                    .contentShape(Rectangle())
                    .help(help)
                    .accessibilityHidden(true)
            }
        }
    }

    /// A chip's name: the chat's as the picker showed it, the name of a chat that ended since, or "chat".
    private func chipName(_ address: ComposerAddress, chats: [ComposerChat]) -> String {
        switch address {
        case .all:
            return "all"
        case let .chat(id):
            if let chat = chats.first(where: { $0.sessionID == id }) {
                return chat.name
            }
            let title = controller.ended.first { $0.id == id }?.title.map(ControlRoomText.oneLine) ?? ""
            return title.isEmpty ? "chat" : title
        }
    }

    /// A key the field hands on, against the composer as it is now; what the field does next.
    static func handle(
        _ key: ControlRoomComposerKey, caret: Int, feed: ComposerFeed, controller: ControlRoomController
    ) -> ControlRoomComposerKeyResult {
        let (chats, others) = (controller.composerChats, controller.composerOthers)
        let picker = controller.composerPicker(in: feed, caret: caret)
        switch key {
        case .up, .down:
            guard picker != nil else { return .ignored }
            controller.composer.movePick(by: key == .up ? -1 : 1, in: feed, caret: caret, chats: chats, others: others)
            return .handled(caret: nil)
        case .send:
            if let picker {
                if let address = picker.highlighted,
                   let at = controller.composer.pick(address, in: feed, caret: caret, chats: chats, others: others) {
                    return .handled(caret: at)
                }
                controller.composer.closePicker(in: feed, caret: caret)
                return .handled(caret: nil)
            }
            controller.submitComposer()
            return .handled(caret: nil)
        case .escape:
            if picker != nil {
                controller.composer.closePicker(in: feed, caret: caret)
                return .handled(caret: nil)
            }
            if controller.composer.isInstead(in: feed) {
                controller.composer.endInstead()
                return .handled(caret: nil)
            }
            return .ignored
        case .deleteAtStart:
            return controller.composer.removeLastAddress(in: feed) ? .handled(caret: 0) : .ignored
        }
    }
}

/// A key the composer's field hands on rather than typing it.
nonisolated enum ControlRoomComposerKey: Equatable, Sendable {
    /// Return without ⇧.
    case send
    case up, down
    case escape
    /// ⌫ with the caret at the start and nothing selected.
    case deleteAtStart
}

/// What the composer did with a key: nothing (the field does what it does with it), or took it, the caret then where
/// it says (else at the end when the text changed, else where it was).
nonisolated enum ControlRoomComposerKeyResult: Equatable, Sendable {
    case ignored
    case handled(caret: Int?)
}

/// Lets the picker's lines pick, and `↑` send, through the field, as Return does: the field's text and caret change
/// together, and a composition under way is confirmed first.
@MainActor
final class ControlRoomComposerHandle {
    fileprivate weak var coordinator: ControlRoomComposerText.Coordinator?

    func pick(_ address: ComposerAddress) {
        coordinator?.pick(address)
    }

    /// `↑`; `withoutField` sends when no field is drawn.
    func submit(withoutField: () -> Void) {
        if let coordinator {
            coordinator.submit()
        } else {
            withoutField()
        }
    }
}

/// The chips, then the text: chips in rows as wide as the field, the text beside the last row's chips when at least
/// `minTextWidth` is left there, else on a row of its own. The text's first line sits in the middle of the chips' row.
struct ControlRoomComposerFlow: Layout {
    /// One line of the text.
    let lineHeight: CGFloat
    var spacing: CGFloat = 5
    var lineSpacing: CGFloat = 4
    var minTextWidth: CGFloat = 96

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 300
        return CGSize(width: width, height: arrange(width: width, subviews: subviews).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let arranged = arrange(width: bounds.width, subviews: subviews)
        // Shorter than the bounds (the `↑` button's height): in their middle.
        let top = bounds.minY + max(0, (bounds.height - arranged.height) / 2)
        for (subview, frame) in zip(subviews, arranged.frames) {
            subview.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: top + frame.minY),
                proposal: ProposedViewSize(width: frame.width, height: frame.height)
            )
        }
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> (frames: [CGRect], height: CGFloat) {
        var frames: [CGRect] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        for (index, subview) in subviews.enumerated() {
            if index == subviews.count - 1 {
                if x > 0, width - x < minTextWidth {
                    y += rowHeight + lineSpacing
                    x = 0
                    rowHeight = 0
                }
                let textWidth = max(width - x, 1)
                let size = subview.sizeThatFits(ProposedViewSize(width: textWidth, height: nil))
                let offset = max(0, (rowHeight - lineHeight) / 2)
                frames.append(CGRect(x: x, y: y + offset, width: textWidth, height: size.height))
                return (frames, max(y + rowHeight, y + offset + size.height))
            }
            let ideal = subview.sizeThatFits(.unspecified)
            let size = subview.sizeThatFits(ProposedViewSize(width: min(ideal.width, width), height: nil))
            if x > 0, x + size.width > width {
                y += rowHeight + lineSpacing
                x = 0
                rowHeight = 0
            }
            frames.append(CGRect(x: x, y: y, width: size.width, height: size.height))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return (frames, y + rowHeight)
    }
}

/// An address in Everyone's field: `@name` in the blue the bubble's addresses take, in a chip (artboard 0's `.chip`),
/// with a button that removes it. Never part of the text.
struct ControlRoomComposerChip: View {
    let name: String
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Text(verbatim: ControlRoomText.composerChip(name))
                .lineLimit(1)
                .truncationMode(.tail)
            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.system(size: 7.5, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 12, height: 12)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusable(false)
            .accessibilityLabel(ControlRoomText.composerRemoveChip(name))
            .help(ControlRoomText.composerRemoveChip(name))
        }
        .font(.system(size: 11.5))
        .foregroundStyle(Color(nsColor: ControlRoomTextColor.blue))
        .padding(.leading, 9)
        .padding(.trailing, 5)
        .padding(.vertical, 2.5)
        .background(Capsule(style: .continuous).fill(Color(nsColor: ControlRoomComposerMetrics.chipFill)))
        .overlay(Capsule(style: .continuous).strokeBorder(Color(nsColor: ControlRoomComposerMetrics.chipBorder), lineWidth: 1))
        .frame(maxWidth: ControlRoomComposerMetrics.chipMaxWidth, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// The `@` picker (0K): `@all` with how many chats are in Workdeck's tmux, then the live chats newest first, each with
/// its repository's tile, its name and "project · state"; one waiting for you or outside Workdeck's tmux dimmed with
/// its note (orange for waiting). The line Return picks has the neutral highlight. A click picks; the keyboard stays in
/// the field. Past six lines it scrolls. Under them each other Mac's badge and its chats in gray, which nothing picks
/// (`ControlRoomComposerOtherRow`).
struct ControlRoomComposerPicker: View {
    let picker: ComposerPicker
    var hoveredOther: String?
    let onPick: (ComposerAddress) -> Void
    /// Opens another Mac's chat; `nil` where nothing can.
    var onOpen: ((String) -> Void)?

    @Environment(\.colorScheme) private var colorScheme

    /// How tall the picker is with `picker`'s lines: all of them up to six and a half, then it scrolls.
    static func height(of picker: ComposerPicker) -> CGFloat {
        min(linesHeight(of: picker), linesLimit) + 2 * ControlRoomComposerMetrics.pickerPadding
    }

    private static let linesLimit = ControlRoomComposerMetrics.pickerVisibleRows * (ControlRoomComposerMetrics.pickerRowHeight
        + ControlRoomComposerMetrics.pickerRowSpacing) - ControlRoomComposerMetrics.pickerRowSpacing

    private static func linesHeight(of picker: ComposerPicker) -> CGFloat {
        let metrics = ControlRoomComposerMetrics.self
        let rows = CGFloat(picker.entries.count + picker.others.reduce(0) { $0 + $1.chats.count })
        let headings = picker.others.reduce(0) { $0 + headingHeight($1, in: picker) }
        let lines = rows + CGFloat(picker.others.count)
        return max(0, rows * metrics.pickerRowHeight + headings + (lines - 1) * metrics.pickerRowSpacing)
    }

    private static func headingHeight(_ mac: ComposerOtherMac, in picker: ComposerPicker) -> CGFloat {
        ControlRoomComposerMetrics.pickerMacHeight + (isFirst(mac, in: picker) ? 0 : ControlRoomComposerMetrics.pickerMacGap)
    }

    /// Nothing stands over it.
    private static func isFirst(_ mac: ComposerOtherMac, in picker: ComposerPicker) -> Bool {
        picker.entries.isEmpty && picker.others.first?.id == mac.id
    }

    var body: some View {
        let metrics = ControlRoomComposerMetrics.self
        let height = Self.height(of: picker) - 2 * metrics.pickerPadding
        let shape = RoundedRectangle(cornerRadius: metrics.pickerRadius, style: .continuous)
        ScrollViewReader { proxy in
            ScrollView {
                // Lazy: another Mac may have hundreds.
                LazyVStack(alignment: .leading, spacing: metrics.pickerRowSpacing) {
                    ForEach(picker.entries) { entry in
                        row(entry).id(entry.address)
                    }
                    ForEach(picker.others) { mac in
                        heading(mac)
                        ForEach(mac.chats) { chat in
                            ControlRoomComposerOtherRow(
                                chat: chat, spoken: ControlRoomText.composerOtherSpoken(chat, on: mac),
                                onOpen: chat.canOpen ? onOpen.map { open in { open(chat.id) } } : nil, isHovered: chat.id == hoveredOther
                            )
                        }
                    }
                }
            }
            .scrollIndicators(.automatic)
            .scrollDisabled(Self.linesHeight(of: picker) <= Self.linesLimit)
            .frame(height: height)
            .onChange(of: picker.highlighted) { _, highlighted in
                if let highlighted {
                    proxy.scrollTo(highlighted)
                }
            }
        }
        .padding(metrics.pickerPadding)
        .background {
            shape.fill(Color(nsColor: metrics.fill))
                .shadow(color: .black.opacity(colorScheme == .dark ? 0.45 : 0.18), radius: 12, y: 8)
        }
        .overlay(shape.strokeBorder(Color(nsColor: metrics.border), lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(ControlRoomText.composerPicker)
    }

    private func heading(_ mac: ComposerOtherMac) -> some View {
        let metrics = ControlRoomComposerMetrics.self
        return HStack(spacing: 7) {
            ControlRoomMacBadge(name: mac.name, fullName: mac.fullName, icon: mac.icon)
            Text(verbatim: ControlRoomText.composerOthers)
                .font(.system(size: 11))
                .foregroundStyle(Color(nsColor: metrics.otherText))
                .lineLimit(1)
        }
        .padding(.horizontal, 7)
        .padding(.top, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: metrics.pickerMacHeight)
        .overlay(alignment: .top) {
            if !Self.isFirst(mac, in: picker) {
                Rectangle().fill(Color(nsColor: metrics.border)).frame(height: 1)
            }
        }
        .frame(height: Self.headingHeight(mac, in: picker), alignment: .bottom)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private func row(_ entry: ComposerPickerEntry) -> some View {
        let metrics = ControlRoomComposerMetrics.self
        let isHighlighted = picker.highlighted == entry.address
        return Button {
            onPick(entry.address)
        } label: {
            HStack(spacing: 8) {
                tile(entry)
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: entry.name)
                        .font(.system(size: 12.5))
                        .foregroundStyle(.primary)
                    Text(verbatim: entry.note)
                        .font(.system(size: 11))
                        .foregroundStyle(entry.dimmed == .waiting ? ControlRoomTint.orange.textStyle : AnyShapeStyle(.secondary))
                }
                .lineLimit(1)
                .truncationMode(.tail)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 7)
            .frame(height: metrics.pickerRowHeight)
            .background {
                if isHighlighted {
                    RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color(nsColor: metrics.highlight))
                }
            }
            .opacity(entry.isPickable ? 1 : metrics.offOpacity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // A click leaves the keyboard in the field, so the picker (shown only while the field has it) stays to the
        // release.
        .focusable(false)
        .disabled(!entry.isPickable)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(ControlRoomText.composerEntrySpoken(entry))
        .accessibilityAddTraits(isHighlighted ? [.isButton, .isSelected] : .isButton)
    }

    @ViewBuilder
    private func tile(_ entry: ComposerPickerEntry) -> some View {
        let size = ControlRoomComposerMetrics.pickerTileSize
        if let project = entry.project {
            ControlRoomTile(kind: .repository(project), size: size)
        } else {
            ControlRoomComposerGrayTile(mark: "@")
        }
    }
}

/// A gray tile of the picker: `@all`'s, and another Mac's chats' with their repository's initial.
private struct ControlRoomComposerGrayTile: View {
    let mark: String

    var body: some View {
        let size = ControlRoomComposerMetrics.pickerTileSize
        RoundedRectangle(cornerRadius: size * 0.3, style: .continuous)
            .fill(Color(nsColor: ControlRoomComposerMetrics.allTile))
            .frame(width: size, height: size)
            .overlay {
                Text(verbatim: mark)
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
            }
            .accessibilityHidden(true)
    }
}

/// Another Mac's chat in the picker (other Macs clarity spec §5): gray, and no button, as it cannot be addressed. Under the
/// pointer it has Open when a pane can show it; the keyboard stays in the field until that is clicked, or the picker would
/// close under the pointer.
struct ControlRoomComposerOtherRow: View {
    let chat: ComposerOtherChat
    let spoken: String
    let onOpen: (() -> Void)?
    @State var isHovered = false

    var body: some View {
        HStack(spacing: 8) {
            ControlRoomComposerGrayTile(mark: ControlRoomText.initial(chat.project))
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: chat.name)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Color(nsColor: ControlRoomComposerMetrics.otherText))
                Text(verbatim: chat.project)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(maxWidth: .infinity, alignment: .leading)
            if isHovered, let onOpen {
                ControlRoomCardButton(title: ControlRoomText.open, isSmall: true, action: onOpen)
            }
        }
        .padding(.horizontal, 7)
        .frame(height: ControlRoomComposerMetrics.pickerRowHeight)
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
        .accessibilityActions {
            if let onOpen {
                Button(ControlRoomText.open, action: onOpen)
            }
        }
    }
}

/// The composer's text: an AppKit text view in a scroll view, as tall as its lines up to `maxLines`, then scrolling. It
/// hands the composer each edit with its caret, and the keys the composer acts on (`ControlRoomComposerKey`); ⇧Enter
/// types a new line. Plain text only: no smart quotes, dashes, replacements or corrections, since what is typed goes to
/// an agent as written. Its undo is its own. It takes the keyboard when clicked, or when `focusTurn` changes.
struct ControlRoomComposerText: NSViewRepresentable {
    static let maxLines = 5
    static let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
    /// One line of `font` as the text view lays it out.
    static let lineHeight: CGFloat = NSLayoutManager().defaultLineHeight(for: font)

    /// The feed the field writes in: another one replaces the field's text whatever it holds.
    let feed: ComposerFeed
    /// What the field shows of the model's text.
    let text: String
    /// What an input method composes in it (`onComposing`): part of what is measured.
    let composing: String
    let isEnabled: Bool
    /// What VoiceOver reads for the empty field.
    let placeholder: String
    let focusTurn: Int
    let handle: ControlRoomComposerHandle
    /// The text the field is to show now: read after an edit, a key or a pick, which may change it.
    let shownText: () -> String
    /// The user changed the text: the caret to show (it moves when an `@all ` became a chip).
    let onEdit: (String, Int) -> Int
    let onCaret: (Int) -> Void
    let onKey: (ControlRoomComposerKey, Int) -> ControlRoomComposerKeyResult
    /// A picker line was clicked: the caret to show, `nil` when nothing was picked.
    let onPick: (ComposerAddress, Int) -> Int?
    /// `↑` was clicked: send what the field holds.
    let onSubmit: () -> Void
    /// The composition an input method has in the field changed: its text, `""` when none.
    let onComposing: (String) -> Void
    let onFocus: (Bool) -> Void

    /// The text view. Notes the modifiers of the key it handles, so ⇧Enter is told from Enter, and whether it is an
    /// auto-repeat, so a held Return acts once.
    final class Field: NSTextView {
        var onFocus: ((Bool) -> Void)?
        var onComposing: ((String) -> Void)?
        /// A composition began, changed or ended (`setMarkedText`, `unmarkText`): set by the coordinator. A composition
        /// cancelled after it replaced a selection takes text away with no text or selection change posted.
        var onCompositionChange: (() -> Void)?
        fileprivate private(set) var keyModifiers: NSEvent.ModifierFlags = []
        fileprivate private(set) var keyIsRepeat = false

        /// The caret, or the selection's start.
        var caret: Int {
            selectedRange().location
        }

        /// Out of the key view loop, as the panes are: neither a window that opens nor Tab hands the field the keyboard
        /// (a click in the list or ↑↓ there never moves it); a click in it, or the composer's focus turn after `No`,
        /// makes it first responder directly.
        override var canBecomeKeyView: Bool {
            false
        }

        override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
            super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
            onCompositionChange?()
        }

        override func unmarkText() {
            super.unmarkText()
            onCompositionChange?()
        }

        /// Tells what is composed now, `""` when nothing is.
        func reportComposing() {
            let composed = hasMarkedText() ? (string as NSString).substring(with: markedRange()) : ""
            onComposing?(composed)
        }

        override func keyDown(with event: NSEvent) {
            let previous = (keyModifiers, keyIsRepeat)
            keyModifiers = event.modifierFlags
            keyIsRepeat = event.isARepeat
            defer { (keyModifiers, keyIsRepeat) = previous }
            super.keyDown(with: event)
        }

        override func becomeFirstResponder() -> Bool {
            let became = super.becomeFirstResponder()
            if became {
                onFocus?(true)
            }
            return became
        }

        override func resignFirstResponder() -> Bool {
            let resigned = super.resignFirstResponder()
            if resigned {
                onFocus?(false)
            }
            return resigned
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ControlRoomComposerText
        var focusTurn: Int
        /// The feed whose text the field holds.
        var feed: ComposerFeed
        weak var field: Field?
        /// The model's text as the field last had it: what an edit reported, or what was shown from the model. The field
        /// is set from the model only when the model's text is another (another feed, a message sent, a chip took an
        /// `@…`, the field turned off): an input method's composition (marked text, which no edit reports until it is
        /// confirmed) is never part of the model's text, so a render while composing leaves it alone.
        private(set) var modelText: String
        /// The field's text is being changed from here: its own notifications are not the user's.
        private var isApplying = false
        private let undo = UndoManager()

        init(_ parent: ControlRoomComposerText) {
            self.parent = parent
            focusTurn = parent.focusTurn
            feed = parent.feed
            modelText = parent.text
        }

        func undoManager(for view: NSTextView) -> UndoManager? {
            undo
        }

        func textDidChange(_ notification: Notification) {
            guard !isApplying else { return }
            reportEdit()
            applyPendingSync()
            field?.reportComposing()
        }

        /// The caret of a rewrite reported while the field was still in its own edit, shown once that edit is over.
        private var pendingSync: Int?

        /// Hands the composer the field's text when it is not what the model has; a rewrite the composer makes (a chip
        /// for `@all `) shows at once, or, reported `inEdit`, once the field's edit is over.
        private func reportEdit(inEdit: Bool = false) {
            // A composition is reported once confirmed: until then it is the input method's.
            guard let field, !field.hasMarkedText(), field.string != modelText else { return }
            modelText = field.string
            let caret = parent.onEdit(field.string, field.caret)
            if inEdit {
                pendingSync = caret
                // `textDidChange` follows an edit; should none come, the next turn shows it.
                DispatchQueue.main.async { [weak self] in self?.applyPendingSync() }
            } else {
                sync(caret: caret)
            }
        }

        private func applyPendingSync() {
            guard let caret = pendingSync else { return }
            pendingSync = nil
            sync(caret: caret)
        }

        /// The selection moves while the text view is still in its edit (a typed character's, before `textDidChange`):
        /// the edit reaches the model, but a rewrite of the field's text waits for the edit's end. Replacing the text in
        /// here left the layout manager on the text before it (a chip typed as `@all ` left its five glyphs behind: what
        /// was typed next did not show, and the caret stood five places in).
        func textViewDidChangeSelection(_ notification: Notification) {
            guard !isApplying, let field else { return }
            reportEdit(inEdit: true)
            parent.onCaret(field.caret)
        }

        /// A composition began, changed or ended: what it composes goes to the view, and a text it left behind (one it
        /// took away when cancelled, one it confirmed) to the model.
        func compositionChanged() {
            guard !isApplying, let field else { return }
            reportEdit()
            field.reportComposing()
        }

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard let field else { return false }
            let key: ControlRoomComposerKey
            switch selector {
            case #selector(NSResponder.insertNewline(_:)):
                if field.hasMarkedText() {
                    // Return confirms a composition an input method left open; it sends nothing.
                    field.unmarkText()
                    reportEdit()
                    return true
                }
                if field.keyModifiers.contains(.shift) {
                    textView.insertNewlineIgnoringFieldEditor(nil)
                    return true
                }
                // A held Return picks or sends once.
                if field.keyIsRepeat {
                    return true
                }
                key = .send
            case #selector(NSResponder.moveUp(_:)):
                key = .up
            case #selector(NSResponder.moveDown(_:)):
                key = .down
            case #selector(NSResponder.cancelOperation(_:)), #selector(NSTextView.complete(_:)):
                key = .escape
            case #selector(NSResponder.deleteBackward(_:)):
                guard textView.selectedRange() == NSRange(location: 0, length: 0) else { return false }
                key = .deleteAtStart
            default:
                return false
            }
            switch parent.onKey(key, field.caret) {
            case let .handled(caret):
                sync(caret: caret)
                return true
            case .ignored:
                // Enter never types a line break, and Esc never opens completions.
                return key == .send || key == .escape
            }
        }

        /// `↑` was clicked: a composition an input method left open is confirmed, as Return confirms it, and reported;
        /// then the whole text is sent and the field shows what is left (nothing, or the draft put aside).
        func submit() {
            if let field, field.hasMarkedText() {
                field.unmarkText()
                reportEdit()
            }
            parent.onSubmit()
            sync(caret: nil)
        }

        /// A line of the picker was clicked: picked as Return picks, and the keyboard back in the field.
        func pick(_ address: ComposerAddress) {
            guard let field else { return }
            if let caret = parent.onPick(address, field.caret) {
                sync(caret: caret)
            }
            if parent.isEnabled, let window = field.window, window.firstResponder !== field {
                window.makeFirstResponder(field)
            }
        }

        /// Shows the text the composer holds now when it differs (a chip took an `@…`, a message went), as one change
        /// that can be undone; then the caret at `caret`, else at the end when the text changed.
        func sync(caret: Int?) {
            guard let field else { return }
            let text = parent.shownText()
            let changed = field.string != text
            if changed {
                isApplying = true
                let whole = NSRange(location: 0, length: (field.string as NSString).length)
                if field.shouldChangeText(in: whole, replacementString: text) {
                    field.replaceCharacters(in: whole, with: text)
                    field.didChangeText()
                }
                isApplying = false
            }
            modelText = text
            let length = (field.string as NSString).length
            // Moving the selection would end a composition's clause.
            guard !field.hasMarkedText(),
                  let at = caret.map({ min(max($0, 0), length) }) ?? (changed ? length : nil) else { return }
            if field.selectedRange() != NSRange(location: at, length: 0) {
                isApplying = true
                field.setSelectedRange(NSRange(location: at, length: 0))
                isApplying = false
            }
            parent.onCaret(at)
        }

        /// The composer shows another text (another feed, the field turned off or on, a draft changed elsewhere): set as
        /// it is, with nothing to undo, the caret at the end. A composition under way is dropped with the text it was in,
        /// while the field's own notifications are ignored, so it reaches no draft. (`↑` and Return go through `sync`.)
        func show(_ text: String) {
            guard let field else { return }
            modelText = text
            isApplying = true
            // The text is another: a composition under way belonged to the one it replaces.
            if field.hasMarkedText() {
                field.inputContext?.discardMarkedText()
                field.unmarkText()
            }
            field.string = text
            let length = (text as NSString).length
            field.setSelectedRange(NSRange(location: length, length: 0))
            isApplying = false
            undo.removeAllActions()
            let onCaret = parent.onCaret
            DispatchQueue.main.async { [weak field] in
                onCaret(length)
                field?.reportComposing()
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.focusRingType = .none

        let field = Field(usingTextLayoutManager: false)
        field.isRichText = false
        field.importsGraphics = false
        field.allowsUndo = true
        field.usesFindBar = false
        field.font = Self.font
        field.textColor = .labelColor
        field.typingAttributes = [.font: Self.font, .foregroundColor: NSColor.labelColor]
        field.drawsBackground = false
        field.focusRingType = .none
        field.textContainerInset = .zero
        field.textContainer?.lineFragmentPadding = 0
        field.textContainer?.widthTracksTextView = true
        field.isVerticallyResizable = true
        field.isHorizontallyResizable = false
        field.autoresizingMask = [.width]
        field.minSize = .zero
        field.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        // What is typed goes to an agent as written.
        field.isAutomaticQuoteSubstitutionEnabled = false
        field.isAutomaticDashSubstitutionEnabled = false
        field.isAutomaticTextReplacementEnabled = false
        field.isAutomaticSpellingCorrectionEnabled = false
        field.isAutomaticLinkDetectionEnabled = false
        field.isAutomaticDataDetectionEnabled = false
        field.isAutomaticTextCompletionEnabled = false
        field.smartInsertDeleteEnabled = false
        field.setAccessibilityLabel(ControlRoomText.composerField)
        field.string = text
        // After the text is set: setting it is no edit of the user's.
        field.delegate = context.coordinator
        field.onFocus = onFocus
        field.onComposing = onComposing
        field.onCompositionChange = { [weak coordinator = context.coordinator] in coordinator?.compositionChanged() }
        scroll.documentView = field
        context.coordinator.field = field
        handle.coordinator = context.coordinator
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        handle.coordinator = coordinator
        guard let field = scroll.documentView as? Field else { return }
        field.onFocus = onFocus
        field.onComposing = onComposing
        // Another feed first, before the field turns off or on: turning it off confirms a composition, which would then
        // land in the new feed's draft. Its text is shown even when it reads the same as this one's. A field turning off
        // drops its composition the same way, rather than confirming it during this update.
        if coordinator.feed != feed || (!isEnabled && field.hasMarkedText()) {
            coordinator.feed = feed
            coordinator.show(text)
        }
        field.isEditable = isEnabled
        field.isSelectable = isEnabled
        field.setAccessibilityPlaceholderValue(placeholder)
        field.setAccessibilityEnabled(isEnabled)
        // Against the model's text as the field last had it, never the field's own string: that holds an input
        // method's composition, which the model has not seen.
        if text != coordinator.modelText {
            coordinator.show(text)
        }
        if coordinator.focusTurn != focusTurn {
            coordinator.focusTurn = focusTurn
            DispatchQueue.main.async { [weak field] in
                guard let field, field.isEditable, let window = field.window, window.firstResponder !== field else { return }
                window.makeFirstResponder(field)
            }
        }
    }

    /// As wide as offered; as tall as the field's lines at that width, a composition's included, one to `maxLines`.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        let width = proposal.width.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 200
        let shown = composing.isEmpty ? text : (nsView.documentView as? NSTextView)?.string ?? text + composing
        return CGSize(width: width, height: Self.height(of: shown, width: width))
    }

    /// The height of `text` laid out as the field lays it out at `width`, one line to `maxLines`. Only `measured` is laid
    /// out, so a long paste costs no more than five lines.
    static func height(of text: String, width: CGFloat) -> CGFloat {
        let storage = NSTextStorage(string: String(measured(text, width: width)), attributes: [.font: font])
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: width, height: lineHeight * CGFloat(maxLines + 1)))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        layout.ensureLayout(for: container)
        var used = layout.usedRect(for: container).height
        if layout.extraLineFragmentTextContainer != nil {
            used = max(used, layout.extraLineFragmentRect.maxY)
        }
        return ceil(min(max(used, lineHeight), lineHeight * CGFloat(maxLines)))
    }

    /// At most this many characters are measured: more than six lines of the narrowest visible glyphs (a hair space is
    /// about 1 pt) hold at any width the field has; characters with no width at all lay out on one line however many.
    static let measuredLimit = 8192

    /// The start of `text` that decides its height: up to the line break that begins a sixth line, and no more than
    /// `measuredLimit` characters; the layout itself stops once six lines are full. Read from the start only as far as
    /// that, whatever the length. `width` is the width it is laid out at.
    static func measured(_ text: String, width: CGFloat) -> Substring {
        let lines = maxLines + 1
        let limit = measuredLimit
        var breaks = 0
        var index = text.startIndex
        var count = 0
        while index < text.endIndex, count < limit {
            if text[index].isNewline {
                breaks += 1
                if breaks == lines { break }
            }
            index = text.index(after: index)
            count += 1
        }
        return text[..<index]
    }
}
