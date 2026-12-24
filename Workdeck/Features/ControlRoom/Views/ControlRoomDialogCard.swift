import AppKit
import SwiftUI

/// The shapes and colors every card shares (artboards 0C, 0E, 0F and 0H draw them alike). Their colors are the
/// artboards' on a dark window; on a light one, the system's (the canvas draws dark only).
nonisolated enum ControlRoomDialogCardMetrics {
    /// Kept free on either side of the card in the area it lies over (the artboards' `max-width: calc(100% - 40px)`), and
    /// under a card as tall as the area.
    static let margin: CGFloat = 20
    static let cornerRadius: CGFloat = 16
    static let verticalPadding: CGFloat = 20
    static let horizontalPadding: CGFloat = 22
    /// Between the card's rows, its buttons included.
    static let rowSpacing: CGFloat = 16
    static let buttonSpacing: CGFloat = 8
    /// The part of the space over the buttons that scrolls with the rows, so the last field's focus ring is not cut off.
    static let ringRoom: CGFloat = 4
    static let buttonRadius: CGFloat = 8

    /// The width of a card drawn `width` pt wide over an area `area` pt wide.
    static func width(_ width: CGFloat, in area: CGFloat) -> CGFloat {
        max(0, min(width, area - 2 * margin))
    }

    /// `#1F2025`; the window's background.
    static let background = NSColor(name: nil) { appearance in
        ControlRoomPaneMetrics.isDark(appearance) ? ControlRoomPaneMetrics.rgb(0x1F, 0x20, 0x25) : system(.windowBackgroundColor, in: appearance)
    }
    /// `#48484E`; the separator.
    static let border = NSColor(name: nil) { appearance in
        ControlRoomPaneMetrics.isDark(appearance) ? ControlRoomPaneMetrics.rgb(0x48, 0x48, 0x4E) : system(.separatorColor, in: appearance)
    }
    /// A card's text: `#ECECEE`; the label color.
    static let text = color(0xEC, 0xEC, 0xEE, light: .labelColor)
    /// Its quieter text, a footnote or a card's second line: `#98989D`; the secondary label color, which reads on a light
    /// window where a tertiary one does not.
    static let note = color(0x98, 0x98, 0x9D, light: .secondaryLabelColor)
    /// A box on the card: `#26272D`; the quaternary fill.
    static let box = color(0x26, 0x27, 0x2D, light: .quaternarySystemFill)
    /// The main button's fill and line, a bar and a radio button: `#0A84FF`; the system blue.
    static let blue = color(0x0A, 0x84, 0xFF, light: .systemBlue)
    /// A button that cannot be undone: `#C9342C`; the system red.
    static let destructive = color(0xC9, 0x34, 0x2C, light: .systemRed)
    /// The title on either: `#ECECEE`; white.
    static let filledText = color(0xEC, 0xEC, 0xEE, light: .white)
    /// Any other button's fill and line, the artboards' `.btn`: white 10 % and 14 %, as the picker's; black on a light window.
    static let buttonFill = ControlRoomPickerMetrics.buttonFill
    static let buttonBorder = ControlRoomPickerMetrics.buttonBorder

    /// An artboard's color on a dark window, the system's `light` on a light one.
    static func color(_ red: Int, _ green: Int, _ blue: Int, light: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            ControlRoomPaneMetrics.isDark(appearance) ? ControlRoomPaneMetrics.rgb(red, green, blue) : system(light, in: appearance)
        }
    }

    /// A system color as `appearance` draws it.
    static func system(_ color: NSColor, in appearance: NSAppearance) -> NSColor {
        var resolved = color
        appearance.performAsCurrentDrawingAppearance {
            resolved = color.usingColorSpace(.sRGB) ?? color
        }
        return resolved
    }
}

/// What a card's keys and a click on its dim do.
struct ControlRoomCardActions {
    /// Whether a click on the dim cancels, asked at the click: a text typed right before it counts, drawn or not.
    let canDismiss: () -> Bool
    let onCancel: () -> Void
    let onConfirm: () -> Void
}

/// The rows of a card that scrolls fade into it at their lower edge while there are more under it, as the quick notes list
/// does. The scroller shows only as one scrolls.
struct ControlRoomCardFade: ViewModifier {
    /// 0 with nothing under the edge, 1 once that is as tall as the fade.
    @State private var strength = 0.0

    private static let height: CGFloat = 30

    /// Scrolls the least that shows `view` clear of the fade.
    static func show(_ view: NSView) {
        guard let document = view.enclosingScrollView?.documentView else { return }
        var shown = view.convert(view.bounds, to: document)
        if !document.isFlipped { shown.origin.y -= height }
        shown.size.height += height
        document.scrollToVisible(shown)
    }

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: Double.self) { scroll in
                let under = scroll.contentSize.height - scroll.visibleRect.maxY
                return under > ScrollCue.tolerance ? min(under / Self.height, 1) : 0
            } action: { _, new in
                strength = new
            }
            .overlay(alignment: .bottom) {
                let color = Color(nsColor: ControlRoomDialogCardMetrics.background)
                LinearGradient(colors: [color.opacity(0), color], startPoint: .top, endPoint: .bottom)
                    .frame(height: Self.height)
                    // Beside the card's border.
                    .padding(.horizontal, 1)
                    .opacity(strength)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
    }
}

/// What the window takes from a card it shows.
struct ControlRoomCardHost {
    let onTakeKeyboard: (ControlRoomPickerKeyboard) -> Void
    /// Gets what the card's answers do each time the card changes it. The close card's are the grid controller's own.
    var onActions: (ControlRoomCardActions) -> Void = { _ in }
}

extension EnvironmentValues {
    /// Set by the window for the card it shows; `nil` for a card drawn on its own.
    @Entry var controlRoomCardHost: ControlRoomCardHost? = nil
}

/// The shell of Control Room's cards (dialogs spec §3) over the dimmed window: `width` pt wide or the area less 40 pt,
/// `top` pt under the area's top and centered in it, its rows 16 pt apart over a row of buttons at its trailing edge (a
/// text that fills the row goes before them). Taller than the area, its rows scroll and its buttons stay.
///
/// Its keys come from the window's key monitor (`ControlRoomWindowKeys`): Esc is `onCancel`, ⌘↩ `onConfirm`, and so is
/// Return outside a multi-line field. A card with fields gives one of them the keyboard itself as it appears (a
/// `FocusState`); a field belongs in the content or, one that must stay in view, over the buttons, which take clicks only
/// (`focusable(false)`). A click on the dim is `onCancel` while `canDismiss`: `false` once text a slip would lose was typed. `label` names the card's
/// modal group for VoiceOver.
///
/// `over` is a list the card has open, drawn over all of it at the row marked with `controlRoomCardAnchor`: one field and
/// rows that take clicks. It has the keyboard, Return included, which ⌘↩ is there too, and no key or click reaches what is
/// under it: a click anywhere else is `onCancel`, as Esc is, which then closes the list only. For a click on the dim
/// `canDismiss` is `true` meanwhile.
///
/// Drawn on its own, outside the window, it is the card alone, as wide as it is offered, with nothing that scrolls or
/// holds the keyboard (SwiftUI's renderer draws neither).
struct ControlRoomDialogCard<Content: View, Buttons: View>: View {
    private let label: String
    private let width: CGFloat
    private let top: CGFloat
    private let actions: ControlRoomCardActions
    private let over: AnyView?
    private let content: Content
    private let buttons: Buttons

    @Environment(\.controlRoomCardHost) private var host
    @Environment(\.colorScheme) private var colorScheme

    private typealias Metrics = ControlRoomDialogCardMetrics

    init(
        label: String, width: CGFloat, top: CGFloat, canDismiss: @autoclosure @escaping () -> Bool,
        onCancel: @escaping () -> Void, onConfirm: @escaping () -> Void, over: AnyView? = nil,
        @ViewBuilder content: () -> Content, @ViewBuilder buttons: () -> Buttons
    ) {
        self.label = label
        self.width = width
        self.top = top
        actions = ControlRoomCardActions(canDismiss: canDismiss, onCancel: onCancel, onConfirm: onConfirm)
        self.over = over
        self.content = content()
        self.buttons = buttons()
    }

    var body: some View {
        if let host {
            ControlRoomCardPlacement(width: width, top: top) {
                card(scrolls: true)
                    .background { ControlRoomCardKeyboard(onTakeKeyboard: host.onTakeKeyboard) }
            }
            .overlayPreferenceValue(ControlRoomCardAnchor.self) { row in
                if let over, let row {
                    GeometryReader { area in
                        // A button, as the window's dim is.
                        Button(action: actions.onCancel) { Color.clear.contentShape(Rectangle()) }
                            .buttonStyle(.plain)
                            .focusable(false)
                            .accessibilityHidden(true)
                        ControlRoomCardOverPlacement(row: area[row]) {
                            Color(nsColor: Metrics.background)
                            over.background { ControlRoomCardCover() }
                        }
                    }
                }
            }
            // Last: what is over the card is the card's too.
            .overlay { ControlRoomCardFront(actions: actions, onActions: host.onActions).allowsHitTesting(false) }
        } else {
            card(scrolls: false)
        }
    }

    private func card(scrolls: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: Metrics.cornerRadius, style: .continuous)
        return ControlRoomCardRows {
            if scrolls {
                ScrollView(.vertical) { rows }
                    .scrollBounceBehavior(.basedOnSize)
                    // The row stays where its list is.
                    .scrollDisabled(over != nil)
                    // The scroller stays clear of the card's round corner.
                    .contentMargins(.top, Metrics.cornerRadius, for: .scrollIndicators)
                    .modifier(ControlRoomCardFade())
            } else {
                rows
            }
            HStack(spacing: Metrics.buttonSpacing) { buttons }
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.top, Metrics.rowSpacing - Metrics.ringRoom)
                .padding(.horizontal, Metrics.horizontalPadding)
                .padding(.bottom, Metrics.verticalPadding)
        }
        .background {
            shape
                .fill(Color(nsColor: Metrics.background))
                .shadow(color: .black.opacity(colorScheme == .dark ? 0.6 : 0.22), radius: 40, y: 30)
            shape.strokeBorder(Color(nsColor: Metrics.border), lineWidth: 1)
        }
        // A click on the card stays on it: none reaches the dim behind it, which cancels.
        .contentShape(shape)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(.isModal)
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: Metrics.rowSpacing) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, Metrics.verticalPadding)
            .padding(.horizontal, Metrics.horizontalPadding)
            .padding(.bottom, Metrics.ringRoom)
    }
}

/// One of a card's buttons as the artboards draw them: 13 pt, padded 6 × 14, or in a row 12 pt and 4 × 11, radius 8, a 1 pt
/// line; the main one blue, one that cannot be undone red. Clicks only: the keyboard stays with the card, whose keys the
/// window's monitor answers.
struct ControlRoomCardButton: View {
    enum Kind {
        case plain, main, destructive
    }

    let title: String
    /// Its key after the title, for the eye only: "⌘↩".
    var key = ""
    var kind = Kind.plain
    /// The title's color on a plain one, when not the card's text's.
    var textColor: NSColor?
    /// In one of the card's rows.
    var isSmall = false
    /// Off, it is dimmed and takes no click.
    var isEnabled = true
    /// What it does is under way: a spinner in the title's place, and no click. The value VoiceOver reads instead.
    var progress: String?
    let action: () -> Void

    private typealias Metrics = ControlRoomDialogCardMetrics

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Metrics.buttonRadius, style: .continuous)
        Button(action: action) {
            Text(verbatim: key.isEmpty ? title : "\(title) \(key)")
                .font(.system(size: isSmall ? 12 : 13))
                .foregroundStyle(Color(nsColor: kind == .plain ? textColor ?? Metrics.text : Metrics.filledText))
                .lineLimit(1)
                .fixedSize()
                // The title keeps its room, so the button keeps its width.
                .opacity(progress == nil ? 1 : 0)
                .overlay {
                    if progress != nil {
                        ProgressView()
                            .controlSize(.small)
                            .environment(\.colorScheme, kind == .plain ? colorScheme : .dark)
                    }
                }
                .padding(.vertical, isSmall ? 4 : 6)
                .padding(.horizontal, isSmall ? 11 : 14)
                .background(shape.fill(fill))
                .overlay(shape.strokeBorder(kind == .plain ? Color(nsColor: Metrics.buttonBorder) : fill, lineWidth: 1))
                .contentShape(shape)
        }
        .buttonStyle(ControlRoomCardPressStyle())
        .focusable(false)
        .disabled(!isEnabled || progress != nil)
        .opacity(isEnabled || progress != nil ? 1 : ControlRoomAnswerLook.dimmed)
        .accessibilityLabel(progress ?? title)
    }

    @Environment(\.colorScheme) private var colorScheme

    private var fill: Color {
        switch kind {
        case .plain: Color(nsColor: Metrics.buttonFill)
        case .main: Color(nsColor: Metrics.blue)
        case .destructive: Color(nsColor: Metrics.destructive)
        }
    }
}

/// The press of everything a card lets one click: dimmed while it is held down. Off, a button looks as it is drawn, where
/// SwiftUI's plain style would dim it once more: a card's fields stay as they are while what it began is under way.
struct ControlRoomCardPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.7 : 1)
    }
}

/// Places the card in the area it lies over: `width` pt wide at most the area less its margins, centered, `top` pt under
/// the area's top, and offered the height left under that.
nonisolated private struct ControlRoomCardPlacement: Layout {
    let width: CGFloat
    let top: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let room = CGSize(
            width: ControlRoomDialogCardMetrics.width(width, in: bounds.width),
            height: max(0, bounds.height - top - ControlRoomDialogCardMetrics.margin)
        )
        subviews.first?.place(at: CGPoint(x: bounds.midX, y: bounds.minY + top), anchor: .top, proposal: ProposedViewSize(room))
    }
}

/// The card's rows over its buttons, as tall as both: the buttons at their height, the rows at theirs or, when the card is
/// offered less, at what the buttons leave (a scroll view then scrolls them).
nonisolated private struct ControlRoomCardRows: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let heights = heights(proposal, subviews)
        let width = proposal.width ?? subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
        return CGSize(width: width, height: heights.rows + heights.buttons)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let heights = heights(ProposedViewSize(bounds.size), subviews)
        subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: heights.rows))
        subviews[1].place(
            at: CGPoint(x: bounds.minX, y: bounds.minY + heights.rows), proposal: ProposedViewSize(width: bounds.width, height: heights.buttons)
        )
    }

    private func heights(_ proposal: ProposedViewSize, _ subviews: Subviews) -> (rows: CGFloat, buttons: CGFloat) {
        guard subviews.count == 2 else { return (0, 0) }
        let natural = subviews.map { $0.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)).height }
        let room = max(0, (proposal.height ?? .infinity) - natural[1])
        return (min(natural[0], room), natural[1])
    }
}

/// The row of a card that has something open over the card.
nonisolated private struct ControlRoomCardAnchor: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil

    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = value ?? nextValue()
    }
}

extension View {
    /// What the card opens over itself hangs from this row.
    func controlRoomCardAnchor() -> some View {
        anchorPreference(key: ControlRoomCardAnchor.self, value: .bounds) { $0 }
    }
}

/// Places what a card opens over itself in the area the card lies over: as wide as its row and `gap` under it, or over it
/// where it does not fit under it and there is more room; as tall as it is or as the room. The first view, the card's own
/// color, goes behind its end at the row: a caption or a note of the card's there would show in its round corners.
nonisolated struct ControlRoomCardOverPlacement: Layout {
    static let gap: CGFloat = 5

    /// In the area's coordinates.
    let row: CGRect

    static func frame(height: CGFloat, row: CGRect, in area: CGRect) -> CGRect {
        let free = area.insetBy(dx: 0, dy: ControlRoomPickerPlacement.margin)
        // A row VoiceOver pressed can be past the card's fold.
        let (bottom, top) = (min(row.minY - gap, free.maxY), max(row.maxY + gap, free.minY))
        let (above, under) = (bottom - free.minY, free.maxY - top)
        let isUnder = height <= under || under >= above
        let shown = max(0, min(height, isUnder ? under : above))
        return CGRect(x: row.minX, y: isUnder ? top : bottom - shown, width: row.width, height: shown)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let height = subviews[1].sizeThatFits(ProposedViewSize(width: row.width, height: nil)).height
        let frame = Self.frame(height: height, row: row, in: CGRect(origin: .zero, size: bounds.size))
        let end = frame.divided(atDistance: ControlRoomPickerMetrics.cornerRadius, from: frame.minY > row.minY ? .minYEdge : .maxYEdge).slice
        for (view, frame) in zip(subviews, [end, frame]) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }
}

/// Lies behind what a card has open over itself, over everything else in it: `ControlRoomCardKeyboard.Holder` tells by it
/// which of the card's views are covered. Never under the mouse.
struct ControlRoomCardCover: NSViewRepresentable {
    final class Cover: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }
    }

    func makeNSView(context: Context) -> Cover {
        let cover = Cover()
        cover.setAccessibilityElement(false)
        return cover
    }

    func updateNSView(_ cover: Cover, context: Context) {}
}

/// Lies over the card, over everything drawn in it, and never under the mouse: with the holder behind the card it marks
/// off the card's views in the window's (`ControlRoomCardKeyboard.Holder.isInCard`). It also hands the window what
/// the card's answers do, each time the card is drawn. While an input method composes in one of its fields a click on the
/// dim does not cancel: the card's own `canDismiss` does not know of that text yet.
struct ControlRoomCardFront: NSViewRepresentable {
    let actions: ControlRoomCardActions
    let onActions: (ControlRoomCardActions) -> Void

    final class Marker: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }
    }

    func makeNSView(context: Context) -> Marker {
        let marker = Marker()
        marker.setAccessibilityElement(false)
        return marker
    }

    func updateNSView(_ marker: Marker, context: Context) {
        onActions(ControlRoomCardActions(
            canDismiss: { [weak marker] in
                !(marker?.window.map(ControlRoomCardKeyboard.Holder.isComposing) ?? false) && actions.canDismiss()
            },
            onCancel: actions.onCancel, onConfirm: actions.onConfirm
        ))
    }
}
