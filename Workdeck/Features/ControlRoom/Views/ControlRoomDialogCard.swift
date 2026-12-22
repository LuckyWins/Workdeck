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
/// `FocusState`); every field belongs in the content, and the buttons take clicks only (`focusable(false)`). A click on
/// the dim is `onCancel` while `canDismiss`: `false` once text a slip would lose was typed. `label` names the card's
/// modal group for VoiceOver.
///
/// Drawn on its own, outside the window, it is the card alone, as wide as it is offered, with nothing that scrolls or
/// holds the keyboard (SwiftUI's renderer draws neither).
struct ControlRoomDialogCard<Content: View, Buttons: View>: View {
    private let label: String
    private let width: CGFloat
    private let top: CGFloat
    private let actions: ControlRoomCardActions
    private let content: Content
    private let buttons: Buttons

    @Environment(\.controlRoomCardHost) private var host
    @Environment(\.colorScheme) private var colorScheme

    private typealias Metrics = ControlRoomDialogCardMetrics

    init(
        label: String, width: CGFloat, top: CGFloat, canDismiss: @autoclosure @escaping () -> Bool,
        onCancel: @escaping () -> Void, onConfirm: @escaping () -> Void,
        @ViewBuilder content: () -> Content, @ViewBuilder buttons: () -> Buttons
    ) {
        self.label = label
        self.width = width
        self.top = top
        actions = ControlRoomCardActions(canDismiss: canDismiss, onCancel: onCancel, onConfirm: onConfirm)
        self.content = content()
        self.buttons = buttons()
    }

    var body: some View {
        if let host {
            ControlRoomCardPlacement(width: width, top: top) {
                card(scrolls: true)
                    .background { ControlRoomCardKeyboard(onTakeKeyboard: host.onTakeKeyboard) }
                    .overlay { ControlRoomCardFront(actions: actions, onActions: host.onActions).allowsHitTesting(false) }
            }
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
                    // The scroller stays clear of the card's round corner.
                    .contentMargins(.top, Metrics.cornerRadius, for: .scrollIndicators)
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
