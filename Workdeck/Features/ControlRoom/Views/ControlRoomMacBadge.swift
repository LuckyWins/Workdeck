import AppKit
import SwiftUI

/// Another Mac by its short name (other Macs clarity spec §1): a small Mac and the name, blue on a blue tint; as a corner mark
/// the Mac alone. It is never cut: what stands beside it is.
struct ControlRoomMacBadge: View {
    enum Size {
        /// In a line of text.
        case text
        /// On an avatar's corner, without the name.
        case corner
        /// In a pane's header.
        case header
        /// In the notch's alerts, in its font: the notch is black whatever the window's appearance.
        case notch
    }

    let name: String
    /// The computer's own, for the tooltip and VoiceOver.
    let fullName: String
    let icon: MacIcon
    var size: Size = .text
    /// It cannot be reached: gray.
    var isOffline = false

    fileprivate nonisolated static let cornerSize = CGSize(width: 15, height: 13)
    fileprivate nonisolated static let cornerRadius: CGFloat = 4

    /// `#8FE0FF`; on a light window dark enough to read on its tint.
    nonisolated static let text = ControlRoomDialogCardMetrics.color(0x8F, 0xE0, 0xFF, light: ControlRoomPaneMetrics.rgb(0x0B, 0x5F, 0x7D))
    /// The notch's blue at 16 %.
    static let fill = tint(dark: 0.16, light: 0.13)
    /// The edge of its chat's pane.
    static let edge = tint(dark: 0.45, light: 0.45)
    private static let notchText = ControlRoomPaneMetrics.rgb(0x8F, 0xE0, 0xFF)
    private static let notchFill = ControlRoomPaneMetrics.rgb(0x64, 0xD2, 0xFF, alpha: 0.16)
    private static let cornerFill = ControlRoomPaneMetrics.rgb(0x64, 0xD2, 0xFF)
    private static let cornerGlyph = ControlRoomPaneMetrics.rgb(0x06, 0x22, 0x2E)

    nonisolated static func tint(dark: CGFloat, light: CGFloat) -> NSColor {
        NSColor(name: nil) { appearance in
            ControlRoomPaneMetrics.isDark(appearance)
                ? ControlRoomPaneMetrics.rgb(0x64, 0xD2, 0xFF, alpha: dark) : ControlRoomPaneMetrics.rgb(0x00, 0x8A, 0xC0, alpha: light)
        }
    }

    /// "mini, Mac mini — sam.rivers"
    nonisolated static func spoken(_ name: String, _ fullName: String) -> String { name == fullName ? name : "\(name), \(fullName)" }

    var body: some View {
        switch size {
        case .corner:
            glyph(7.5)
                .foregroundStyle(Color(nsColor: Self.cornerGlyph))
                .frame(width: Self.cornerSize.width, height: Self.cornerSize.height)
                .background(Color(nsColor: Self.cornerFill), in: RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(fullName)
        case .text, .header, .notch:
            HStack(spacing: 4) {
                glyph(8)
                Text(verbatim: name)
                    .font(size == .notch ? Terminal.font(weight: .semibold) : .system(size: 10.5, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(textStyle)
            .padding(.horizontal, 5)
            .frame(height: height)
            .background(fillStyle, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .fixedSize()
            .help(fullName)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Self.spoken(name, fullName))
        }
    }

    private var height: CGFloat {
        switch size {
        case .text, .corner: 15
        case .header: 16
        case .notch: 17
        }
    }

    private var textStyle: AnyShapeStyle {
        if size == .notch { return AnyShapeStyle(Color(nsColor: Self.notchText)) }
        return isOffline ? AnyShapeStyle(.secondary) : ControlRoomTint.otherMac.textStyle
    }

    private var fillStyle: Color {
        if size == .notch { return Color(nsColor: Self.notchFill) }
        return isOffline ? .primary.opacity(0.08) : Color(nsColor: Self.fill)
    }

    private func glyph(_ size: CGFloat) -> some View {
        Image(systemName: icon.symbol).font(.system(size: size, weight: .semibold))
    }
}

/// Another Mac's mark on an avatar's corner. The avatar is cut around it, so what lies under both, a picked row's gray too, shows
/// between them.
struct ControlRoomMacMark: ViewModifier {
    let name: String
    let fullName: String
    let icon: MacIcon

    /// How far the mark reaches past the avatar's corner.
    private nonisolated static let reach = CGSize(width: 1, height: 3)

    func body(content: Content) -> some View {
        content
            .clipShape(Cut(), style: FillStyle(eoFill: true))
            .overlay(alignment: .bottomTrailing) {
                ControlRoomMacBadge(name: name, fullName: fullName, icon: icon, size: .corner)
                    .offset(Self.reach)
            }
    }

    /// All but the mark's place and a gap around it.
    private nonisolated struct Cut: Shape {
        private static let gap: CGFloat = 2

        func path(in rect: CGRect) -> Path {
            let size = ControlRoomMacBadge.cornerSize
            let mark = CGRect(origin: CGPoint(x: rect.maxX + reach.width - size.width, y: rect.maxY + reach.height - size.height), size: size)
            // The ring may be drawn a little past the avatar.
            var path = Path(rect.insetBy(dx: -20, dy: -20))
            path.addRoundedRect(
                in: mark.insetBy(dx: -Self.gap, dy: -Self.gap),
                cornerSize: CGSize(width: ControlRoomMacBadge.cornerRadius + Self.gap, height: ControlRoomMacBadge.cornerRadius + Self.gap), style: .continuous
            )
            return path
        }
    }
}
