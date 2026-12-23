import AppKit
import SwiftUI

/// The shapes and colors of the card that builds a grid (artboard 0V) beside those every card shares.
nonisolated enum ControlRoomOwnGridMetrics {
    static let width: CGFloat = 700
    static let top: CGFloat = 60
    /// The most room the drawn grid has; it takes the window's grid's proportions in it.
    static let box = CGSize(width: 572, height: 368)
    /// No smaller than this one way, however wide or tall the window's grid is: the buttons beside it need room.
    static let least = CGSize(width: 260, height: 160)
    /// Around the box.
    static let inset: CGFloat = 4
    /// From the drawing to the buttons beside and under it.
    static let gap: CGFloat = 12
    /// The room to the right of the box, for a row's buttons or the dashed one.
    static let side: CGFloat = 82
    static let addWidth: CGFloat = 34
    static let under: CGFloat = 30
    static let step: CGFloat = 24
    static let stepSpacing: CGFloat = 6
    static let radius: CGFloat = 9
    static let stepRadius: CGFloat = 7
    /// A step past a limit.
    static let dimmed: Double = 0.3

    static let pane = ControlRoomDialogCardMetrics.color(0x12, 0x12, 0x14, light: .textBackgroundColor)
    static let number = ControlRoomDialogCardMetrics.color(0x8E, 0x8E, 0x93, light: .secondaryLabelColor)
    static let dash = ControlRoomDialogCardMetrics.color(0x5A, 0x5B, 0x63, light: .tertiaryLabelColor)
    static let addText = ControlRoomDialogCardMetrics.color(0xC7, 0xC7, 0xCC, light: .secondaryLabelColor)
    /// The picked way, on `ControlRoomLayoutSwitch.track`.
    static let picked = NSColor(name: nil) { appearance in
        ControlRoomPaneMetrics.isDark(appearance) ? NSColor(white: 1, alpha: 0.18) : .white
    }
    static let hovered = NSColor(name: nil) { appearance in
        ControlRoomPaneMetrics.isDark(appearance) ? NSColor(white: 1, alpha: 0.18) : NSColor(white: 0, alpha: 0.12)
    }

    /// `grid`, the window's, drawn as large as `box` lets it be.
    static func drawing(of grid: CGSize, in box: CGSize = box) -> CGSize {
        guard grid.width > 0, grid.height > 0 else { return box }
        let scale = min(box.width / grid.width, box.height / grid.height)
        return CGSize(width: max(min(least.width, box.width), grid.width * scale), height: max(least.height, grid.height * scale))
    }

    /// The smallest pane of `grid`, in the drawing.
    static func smallestPane(of grid: CGSize, drawn: CGSize) -> CGSize {
        guard grid.width > 0, grid.height > 0 else { return .zero }
        let smallest = ControlRoomPaneMetrics.smallestPane
        return CGSize(width: smallest.width * drawn.width / grid.width, height: smallest.height * drawn.height / grid.height)
    }
}

/// The card that builds a grid of one's own, or changes one (control room pane sizes spec §6, artboard 0V): the grid drawn
/// large, with its borders to drag and buttons for its panes. Save shows it at once.
struct ControlRoomOwnGridCard: View {
    let model: OwnGridModel
    let dialogs: ControlRoomDialogs

    /// What the card has across, less in a narrow window.
    @State private var room = Metrics.width - 2 * ControlRoomDialogCardMetrics.horizontalPadding
    @State private var deleteHasKeyboard = false
    /// The − or + with the keyboard, and the one that is to take it.
    @State private var focusedStep: Step?
    @State private var nextStep: Step?
    @Environment(\.controlRoomAnnounce) private var announce

    private typealias Metrics = ControlRoomOwnGridMetrics
    private typealias Words = ControlRoomText

    private struct Step: Equatable {
        let line: Int
        let adds: Bool
    }

    var body: some View {
        let title = model.isEditing ? Words.editGridTitle : Words.newGrid
        ControlRoomDialogCard(
            label: title, width: Metrics.width, top: Metrics.top, canDismiss: !model.isChanged, onCancel: dialogs.close, onConfirm: save
        ) {
            HStack(spacing: 10) {
                Text(verbatim: title)
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(Color(nsColor: ControlRoomDialogCardMetrics.text))
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                Text(verbatim: Words.ownGridMadeOf)
                    .font(.system(size: 12))
                    .foregroundStyle(Color(nsColor: ControlRoomDialogCardMetrics.note))
                    .accessibilityHidden(true)
                ways
            }
            builder
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { room = $0 }
        } buttons: {
            Text(verbatim: model.note)
                .font(.system(size: 12.5))
                .foregroundStyle(Color(nsColor: ControlRoomDialogCardMetrics.note))
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            if model.isEditing {
                ControlRoomCardButton(title: Words.deleteGrid, textColor: ControlRoomChoiceMetrics.error, action: delete)
                    .accessibilityHidden(true)
                    .modifier(ControlRoomChoiceFocus(isOn: deleteHasKeyboard, radius: ControlRoomDialogCardMetrics.buttonRadius))
                    .overlay { ControlRoomCardStop(label: Words.deleteGrid, onFocusChange: { deleteHasKeyboard = $0 }, action: delete) }
            }
            ControlRoomCardButton(title: Words.paneCloseCancel, action: dialogs.close)
            ControlRoomCardButton(title: Words.ownGridSave, kind: .main, action: save)
        }
        .onChange(of: model.note) { announce(model.note) }
    }

    /// Saved first: closed first, the card would give the keyboard to a pane the grid is about to lose.
    private func save() {
        model.save()
        dialogs.close()
    }

    private func delete() {
        model.delete()
        dialogs.close()
    }

    private var ways: some View {
        HStack(spacing: 2) {
            ForEach([ControlRoomGridShape.Axis.columns, .rows], id: \.self) { axis in
                let isPicked = model.shape.axis == axis
                let title = axis == .columns ? Words.ownGridColumns : Words.ownGridRows
                ControlRoomOwnGridButton(label: title, isPicked: isPicked, action: { model.turn(axis) }) { _ in
                    Text(verbatim: title)
                        .font(.system(size: 12.5))
                        .foregroundStyle(Color(nsColor: ControlRoomDialogCardMetrics.text))
                        .fixedSize()
                        .padding(.vertical, 4)
                        .padding(.horizontal, 12)
                        .background {
                            if isPicked {
                                RoundedRectangle(cornerRadius: Metrics.stepRadius, style: .continuous).fill(Color(nsColor: Metrics.picked))
                            }
                        }
                }
            }
        }
        .padding(3)
        .background(RoundedRectangle(cornerRadius: Metrics.radius, style: .continuous).fill(Color(nsColor: ControlRoomLayoutSwitch.track)))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Words.ownGridMadeOf)
    }

    // MARK: The grid

    private var builder: some View {
        let box = CGSize(width: max(0, min(Metrics.box.width, room - Metrics.side)), height: Metrics.box.height)
        let grid = model.gridSize()
        let size = Metrics.drawing(of: grid, in: box)
        let smallest = Metrics.smallestPane(of: grid, drawn: size)
        // A narrow grid stands in the middle of its room.
        let area = CGRect(x: Metrics.inset + (box.width - size.width) / 2, y: Metrics.inset, width: size.width, height: size.height)
        let frames = model.shape.frames(in: area, smallest: smallest)
        return ZStack(alignment: .topLeading) {
            ForEach(Array(frames.enumerated()), id: \.offset) { index, frame in
                pane(index + 1).placed(in: frame)
            }
            ControlRoomGridBorders(shape: model.shape, smallest: smallest, isEnabled: true, onResize: model.resize(to:), onEnd: {})
                .placed(in: area)
            ForEach(model.shape.lines.indices, id: \.self) { line in
                steps(line, frames: frames, beside: area)
            }
            addLine(in: CGRect(origin: .zero, size: size), smallest: smallest).placed(in: model.shape.axis == .columns
                ? CGRect(x: area.maxX + Metrics.gap, y: area.minY, width: Metrics.addWidth, height: area.height)
                : CGRect(x: area.minX, y: area.maxY + Metrics.gap, width: area.width, height: Metrics.under))
        }
        .frame(height: area.maxY + Metrics.gap + Metrics.under + 6, alignment: .topLeading)
    }

    private func pane(_ number: Int) -> some View {
        let shape = RoundedRectangle(cornerRadius: Metrics.radius, style: .continuous)
        return shape.fill(Color(nsColor: Metrics.pane))
            .overlay(shape.strokeBorder(Color(nsColor: ControlRoomPickerMetrics.divider), lineWidth: 1))
            .overlay {
                Text(verbatim: "\(number)")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(Color(nsColor: Metrics.number))
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Words.ownGridPane(number))
    }

    /// − and + of a column under it, of a row beside it.
    private func steps(_ line: Int, frames: [CGRect], beside area: CGRect) -> some View {
        let axis = model.shape.axis
        let isColumns = axis == .columns
        let frame = frames.indices.filter { model.shape.place(of: $0).line == line }.map { frames[$0] }.reduce(CGRect.null) { $0.union($1) }
        let both = 2 * Metrics.step + Metrics.stepSpacing
        // A low row has them side by side.
        let isStacked = !isColumns && frame.height >= both
        let layout = isStacked ? AnyLayout(VStackLayout(spacing: Metrics.stepSpacing)) : AnyLayout(HStackLayout(spacing: Metrics.stepSpacing))
        return layout {
            step("−", line: line, adds: false, isEnabled: model.canTakePane(from: line)) { takePane(from: line) }
            step("+", line: line, adds: true, isEnabled: model.canAddPane(to: line)) { model.addPane(to: line) }
        }
        .placed(in: isColumns
            ? CGRect(x: frame.midX - both / 2, y: area.maxY + Metrics.gap, width: both, height: Metrics.under)
            : CGRect(x: area.maxX + Metrics.gap, y: frame.midY - both / 2, width: isStacked ? Metrics.under : both, height: both))
    }

    /// With the last pane the column goes, and the last column's buttons with it: the keyboard goes on to those of the
    /// column that is the last one now, or Tab would begin at the card's top again.
    private func takePane(from line: Int) {
        let focused = focusedStep
        model.takePane(from: line)
        let last = model.shape.lines.count - 1
        guard let focused, focused.line > last else { return }
        nextStep = Step(line: last, adds: focused.adds || !model.canTakePane(from: last))
    }

    private func step(_ sign: String, line: Int, adds: Bool, isEnabled: Bool, action: @escaping () -> Void) -> some View {
        let label = Words.ownGridStep(model.shape.axis, line: line + 1, adds: adds)
        let step = Step(line: line, adds: adds)
        return ControlRoomOwnGridButton(
            label: label, isEnabled: isEnabled, takesKeyboard: nextStep == step, onTookKeyboard: { nextStep = nil },
            onFocusChange: { hasKeyboard in
                if hasKeyboard { focusedStep = step } else if focusedStep == step { focusedStep = nil }
            }, action: action
        ) { isHovered in
            let shape = RoundedRectangle(cornerRadius: Metrics.stepRadius, style: .continuous)
            Text(verbatim: sign)
                .font(.system(size: 14))
                .foregroundStyle(Color(nsColor: ControlRoomDialogCardMetrics.text))
                .frame(width: Metrics.step, height: Metrics.step)
                .background(shape.fill(Color(nsColor: isHovered ? Metrics.hovered : ControlRoomDialogCardMetrics.buttonFill)))
                .overlay(shape.strokeBorder(Color(nsColor: ControlRoomDialogCardMetrics.buttonBorder), lineWidth: 1))
        }
    }

    private func addLine(in area: CGRect, smallest: CGSize) -> some View {
        let axis = model.shape.axis
        return ControlRoomOwnGridButton(
            label: Words.ownGridAddLine(axis), isEnabled: model.canAddLine, radius: Metrics.radius,
            action: { model.addLine(drawsEqual: { !$0.canResize(lineBordersIn: area, smallest: smallest) }) }
        ) { isHovered in
            let shape = RoundedRectangle(cornerRadius: Metrics.radius, style: .continuous)
            Text(verbatim: axis == .columns ? "+" : Words.ownGridAddRow)
                .font(.system(size: 12))
                .foregroundStyle(Color(nsColor: Metrics.addText))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(shape.fill(isHovered ? Color(nsColor: Metrics.hovered) : .clear))
                .overlay(shape.strokeBorder(Color(nsColor: Metrics.dash), style: StrokeStyle(lineWidth: 1, dash: [3, 3])))
        }
    }
}

/// A button of the card: clicks through SwiftUI, Tab, Space and VoiceOver through its `ControlRoomCardStop`.
private struct ControlRoomOwnGridButton<Look: View>: View {
    let label: String
    /// `nil` for a button that picks nothing.
    var isPicked: Bool?
    var isEnabled = true
    var radius = ControlRoomOwnGridMetrics.stepRadius
    var takesKeyboard = false
    var onTookKeyboard: () -> Void = {}
    var onFocusChange: (Bool) -> Void = { _ in }
    let action: () -> Void
    @ViewBuilder let look: (_ isHovered: Bool) -> Look

    @State private var isHovered = false
    @State private var hasKeyboard = false

    var body: some View {
        Button(action: action) { look(isHovered && isEnabled).contentShape(Rectangle()) }
            .buttonStyle(ControlRoomCardPressStyle())
            .focusable(false)
            .disabled(!isEnabled)
            .opacity(isEnabled ? 1 : ControlRoomOwnGridMetrics.dimmed)
            .accessibilityHidden(true)
            .modifier(ControlRoomChoiceFocus(isOn: hasKeyboard, radius: radius))
            .overlay {
                ControlRoomCardStop(
                    label: label, isPicked: isPicked, isEnabled: isEnabled, takesKeyboard: takesKeyboard, onTookKeyboard: onTookKeyboard,
                    onFocusChange: {
                        hasKeyboard = $0
                        onFocusChange($0)
                    }, action: action
                )
            }
            .onHover { isHovered = $0 }
            .help(isPicked == nil ? label : "")
    }
}

private extension View {
    /// In that part of a stack with a leading top.
    func placed(in frame: CGRect) -> some View {
        self.frame(width: frame.width, height: frame.height).offset(x: frame.minX, y: frame.minY)
    }
}
