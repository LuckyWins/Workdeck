import AppKit
import SwiftUI
import SystemConfiguration

/// What the New chat card takes from the Mac beside its model: tests give their own.
struct ControlRoomNewChatSystem {
    /// This Mac's name, as Sharing's settings have it.
    let macName: () -> String
    /// The system's folder panel; `nil` when it was cancelled.
    let chooseFolder: @MainActor () async -> URL?

    static let mac = ControlRoomNewChatSystem(
        macName: { (SCDynamicStoreCopyComputerName(nil, nil) as String?).flatMap { $0.isEmpty ? nil : $0 } ?? "Mac" },
        chooseFolder: {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.allowsMultipleSelection = false
            panel.canCreateDirectories = true
            panel.prompt = ControlRoomText.newChatUseFolder
            panel.message = ControlRoomText.newChatWhichFolder
            // A sheet of Control Room's window, the key one: the link was clicked or pressed in it.
            guard let window = NSApp.keyWindow else { return nil }
            return await panel.beginSheetModal(for: window) == .OK ? panel.url : nil
        }
    )
}

extension EnvironmentValues {
    @Entry var controlRoomNewChatSystem: ControlRoomNewChatSystem = .mac
}

extension NewChatModel {
    /// The picked project is among the rows: a search that leaves it out shows no project to start.
    var isPickShown: Bool {
        project.map(shownProjects.contains) ?? false
    }

    /// Types in the search. What it leaves out cannot stay picked unseen: the first match is picked instead.
    func find(_ text: String) {
        query = text
        pickShown()
    }

    func pickShown() {
        guard !query.isEmpty, !isPickShown, let first = shownProjects.first else { return }
        pick(first)
    }

    /// ↑↓ in the search: the row `offset` rows from the picked one, held at both ends.
    func movePick(by offset: Int) {
        let rows = shownProjects
        guard !rows.isEmpty else { return }
        let index = project.flatMap(rows.firstIndex)
        pick(rows[index.map { min(max($0 + offset, 0), rows.count - 1) } ?? 0])
    }
}

/// The card's Agent and Account beside each other, the artboard's `flex: 1 1 200px` and `2 1 320px`, 16 pt apart; one
/// under the other where they do not both fit.
nonisolated struct ControlRoomNewChatCardColumns: Layout {
    static let spacing: CGFloat = 16

    static func widths(in width: CGFloat) -> (agent: CGFloat, account: CGFloat)? {
        let free = width - spacing - 200 - 320
        return free < 0 ? nil : (200 + free / 3, 320 + 2 * free / 3)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 200 + 320 + Self.spacing
        let heights = heights(subviews, in: width)
        let isBeside = Self.widths(in: width) != nil
        return CGSize(width: width, height: isBeside ? heights.max() ?? 0 : heights.reduce(0, +) + Self.spacing)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        if let widths = Self.widths(in: bounds.width) {
            // The taller side's height to both: their cards are as tall as each other.
            let height = heights(subviews, in: bounds.width).max()
            subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(width: widths.agent, height: height))
            let second = CGPoint(x: bounds.minX + widths.agent + Self.spacing, y: bounds.minY)
            subviews[1].place(at: second, proposal: ProposedViewSize(width: widths.account, height: height))
        } else {
            subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: nil))
            let second = CGPoint(x: bounds.minX, y: bounds.minY + heights(subviews, in: bounds.width)[0] + Self.spacing)
            subviews[1].place(at: second, proposal: ProposedViewSize(width: bounds.width, height: nil))
        }
    }

    private func heights(_ subviews: Subviews, in width: CGFloat) -> [CGFloat] {
        guard subviews.count == 2 else { return [0, 0] }
        let widths = Self.widths(in: width) ?? (width, width)
        return [
            subviews[0].sizeThatFits(ProposedViewSize(width: widths.agent, height: nil)).height,
            subviews[1].sizeThatFits(ProposedViewSize(width: widths.account, height: nil)).height,
        ]
    }
}

/// The New chat card (dialogs spec §4, artboard 0C) on the shell every card shares: the project, the Mac, the agent, its
/// account, the branch and the first message, then where the chat opens, Cancel and "Start chat ⌘↩". The search has the
/// keyboard as it opens: ↑↓ move the picked project there and what is typed picks its first match; Tab goes through the
/// rest, where Space picks. Until a start is over nothing here changes and Cancel is off; one that failed says why over
/// the footer and leaves everything as it was. What is typed lives in the model, in memory only.
struct ControlRoomNewChatCard: View {
    static let width: CGFloat = 700
    static let top: CGFloat = 60
    /// Three rows of projects, 32 pt each and 6 pt apart.
    static let projectsHeight: CGFloat = 3 * 32 + 2 * 6
    static let branchFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    /// The longest name Workdeck suggests, whole: 40 characters, 2 pt of AppKit's own at each end, the caret after them, and
    /// the box's 8 pt.
    static let branchWidth: CGFloat = {
        let name = String(repeating: "0", count: GitCheckout.maxSuggestion) as NSString
        return ceil(name.size(withAttributes: [.font: branchFont]).width) + 2 * 2 + 2 + 2 * 8
    }()

    let model: NewChatModel
    let dialogs: ControlRoomDialogs

    /// The card's one-line fields, which SwiftUI turns off as the chat starts and AppKit then takes the keyboard from.
    private enum Field {
        case search, branch
    }

    @Environment(\.controlRoomNewChatSystem) private var system
    /// The one-line field that has the keyboard.
    @State private var focused: Field?
    /// The one that is to take it.
    @State private var takesKeyboard: Field? = .search
    @State private var messageHasKeyboard = false
    @State private var linkHasKeyboard = false
    @State private var linkIsHovered = false
    /// The Branch row as last drawn: it stays while git is asked about the next project, so the card does not jump with
    /// every ↑↓. Nothing starts meanwhile.
    @State private var lastBranchRow: BranchRow?

    /// What the Branch row says of the picked project's checkout.
    private struct BranchRow: Equatable {
        var current: String
        var choice: BranchChoice
        var note: String?
    }

    private typealias Metrics = ControlRoomDialogCardMetrics

    var body: some View {
        ControlRoomDialogCard(
            label: ControlRoomText.newChatTitle, width: Self.width, top: Self.top, canDismiss: !model.isStarting && model.message.isEmpty,
            onCancel: cancel, onConfirm: start
        ) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(verbatim: ControlRoomText.newChatTitle)
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(Color(nsColor: Metrics.text))
                    .accessibilityAddTraits(.isHeader)
                Text(verbatim: ControlRoomText.newChatWays)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Color(nsColor: Metrics.note))
                    .accessibilityHidden(true)
            }
            section(ControlRoomText.newChatProject) { projects }
            section(ControlRoomText.newChatMac) { macs }
            ControlRoomNewChatCardColumns {
                section(ControlRoomText.newChatAgent) { agents }
                section(ControlRoomText.newChatAccount) { accounts }
            }
            if let branchRow {
                section(ControlRoomText.newChatBranch) { branch(branchRow) }
            }
            section(ControlRoomText.newChatFirstMessage) { message }
        } buttons: {
            HStack(spacing: 10) {
                footer
                ControlRoomCardButton(title: ControlRoomText.paneCloseCancel, isEnabled: !model.isStarting, action: cancel)
                ControlRoomCardButton(
                    title: ControlRoomText.newChatStart, key: ControlRoomText.confirmKey, kind: .main, isEnabled: canStart,
                    progress: model.isStarting ? ControlRoomText.newChatStarting : nil, action: start
                )
            }
        }
        // The chats on disk are read while the search already holds text.
        .onChange(of: model.projects) { model.pickShown() }
        .onChange(of: branchRow, initial: true) { lastBranchRow = $1 }
        .onChange(of: model.error) { _, error in
            if let error { AccessibilityNotification.Announcement(error).post() }
        }
    }

    // MARK: What its buttons do

    private var canStart: Bool {
        model.canStart && model.isPickShown
    }

    private func cancel() {
        guard !model.isStarting else { return }
        dialogs.close()
    }

    /// Closes the card once the chat runs; its pane has asked for the keyboard then and gets it, unless another window had it
    /// as the chat came.
    private func start() {
        guard canStart else { return model.sayReading() }
        let (opening, field) = (dialogs.openings, focused)
        // At once: the fields are off before the next key comes.
        Task.immediate {
            if await model.start() {
                dialogs.close(opening: opening)
            } else {
                takesKeyboard = field
            }
        }
    }

    private func chooseFolder() {
        guard !model.isStarting else { return }
        Task {
            if let folder = await system.chooseFolder() { model.pick(folder: folder) }
        }
    }

    // MARK: Its rows

    private func section(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: title.uppercased())
                .font(.system(size: 11, weight: .semibold))
                .tracking(0.66)
                .foregroundStyle(Color(nsColor: Self.caption))
                .accessibilityLabel(title)
                .accessibilityAddTraits(.isHeader)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// `#8E8E93`; the secondary label color.
    private static let caption = ControlRoomDialogCardMetrics.color(0x8E, 0x8E, 0x93, light: .secondaryLabelColor)

    @ViewBuilder
    private var projects: some View {
        ControlRoomPlainLineField(
            text: model.query, placeholder: ControlRoomText.newChatFind, isEnabled: !model.isStarting, takesFocus: takesKeyboard == .search,
            onFocused: { takesKeyboard = nil }, onChange: model.find, onSubmit: start, onFocusChange: { focusChanged(.search, $0) },
            label: ControlRoomText.newChatFind, font: .systemFont(ofSize: 13), textColor: Metrics.text, onMove: model.movePick
        )
        .modifier(ControlRoomCardFieldBox(hasKeyboard: focused == .search) { takesKeyboard = .search })
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                let shown = model.shownProjects
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(shown) { project in
                        ControlRoomNewChatProjectRow(project: project, isPicked: project == model.project, isEnabled: !model.isStarting) {
                            model.pick(project)
                        }
                    }
                    if shown.isEmpty {
                        Text(verbatim: model.isReadingProjects ? ControlRoomText.newChatReading
                            : model.query.isEmpty ? ControlRoomText.newChatNoProjects : ControlRoomText.newChatNoMatch)
                            .font(.system(size: 12.5))
                            .foregroundStyle(Color(nsColor: Metrics.note))
                            .padding(.horizontal, 8)
                            .frame(height: 32)
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            // As tall whatever it lists, so a search moves nothing under it.
            .frame(height: Self.projectsHeight)
            .onChange(of: model.project, initial: true) { _, project in
                if let project { proxy.scrollTo(project.id) }
            }
        }
        Button(action: chooseFolder) {
            Text(verbatim: ControlRoomText.newChatChooseFolder)
                .font(.system(size: 12.5))
                .foregroundStyle(Color(nsColor: linkIsHovered ? ControlRoomChoiceMetrics.linkHovered : ControlRoomChoiceMetrics.link))
                .padding(.vertical, 2)
                .padding(.horizontal, 8)
                .modifier(ControlRoomChoiceFocus(isOn: linkHasKeyboard, radius: 6))
                .contentShape(Rectangle())
        }
        .buttonStyle(ControlRoomCardPressStyle())
        .pointerStyle(.link)
        .focusable(false)
        .disabled(model.isStarting)
        .onHover { linkIsHovered = $0 }
        .accessibilityHidden(true)
        .overlay {
            ControlRoomCardStop(
                label: ControlRoomText.newChatChooseFolder, isEnabled: !model.isStarting, onFocusChange: { linkHasKeyboard = $0 }, action: chooseFolder
            )
        }
    }

    /// Other Macs come later (dialogs spec §1): there is nothing to pick here yet.
    private var macs: some View {
        ControlRoomChoiceRow {
            let name = system.macName()
            ControlRoomChoiceCard(title: name, note: ControlRoomText.newChatThisMac(chats: model.liveChatCount), help: name, isPicked: true)
            ControlRoomChoiceCard(title: ControlRoomText.newChatOtherMacs, note: ControlRoomText.newChatComingSoon, isPicked: false, isOffered: false)
        }
    }

    private var agents: some View {
        ControlRoomChoiceRow(fillsHeight: true) {
            ControlRoomChoiceCard(
                title: "✻ Claude Code", note: model.versions[.claudeCode] ?? "", spokenTitle: "Claude Code", isPicked: model.agent == .claudeCode,
                isEnabled: !model.isStarting
            ) { model.agent = .claudeCode }
            ControlRoomChoiceCard(
                title: "◎ Codex", note: model.codexNote ?? model.versions[.codex] ?? "", spokenTitle: "Codex", isPicked: model.agent == .codex,
                isOffered: model.codexNote == nil, isEnabled: !model.isStarting
            ) { model.agent = .codex }
        }
    }

    @ViewBuilder
    private var accounts: some View {
        if let note = model.accountNote {
            Text(verbatim: note)
                .font(.system(size: 12.5))
                .foregroundStyle(Color(nsColor: Metrics.note))
                .padding(.vertical, 8)
                // As tall as the accounts, whose place it takes.
                .frame(minHeight: 56, alignment: .topLeading)
        } else {
            // Its resets count down.
            TimelineView(.everyMinute) { _ in
                let picked = model.account
                ControlRoomChoiceRow(fillsHeight: true) {
                    ForEach(model.accounts) { account in
                        ControlRoomChoiceCard(
                            title: account.name, note: ControlRoomText.accountUse(account, now: model.now), help: account.name,
                            isPicked: account.name == picked, isEnabled: !model.isStarting, usage: account
                        ) { model.account = account.name }
                    }
                }
            }
        }
    }

    /// `nil` outside git.
    private var branchRow: BranchRow? {
        guard model.isCheckoutKnown else { return lastBranchRow }
        guard model.hasBranchRow else { return nil }
        return BranchRow(current: ControlRoomText.newChatCurrentBranch(model.currentBranch), choice: model.branch, note: model.branchNote)
    }

    @ViewBuilder
    private func branch(_ row: BranchRow) -> some View {
        ControlRoomRadioLine(
            title: ControlRoomText.newChatOnCurrentBranch, spokenDetail: row.current, isPicked: row.choice == .current, isEnabled: !model.isStarting,
            onPick: { model.branch = .current }
        ) {
            Text(verbatim: row.current)
                .font(.system(size: 13, design: .monospaced))
                .foregroundStyle(Color(nsColor: Metrics.note))
                .lineLimit(1)
                .truncationMode(.middle)
        }
        HStack(spacing: 2) {
            ControlRoomRadioLine(
                title: ControlRoomText.newChatOnWorktree, isPicked: row.choice == .worktree, isEnabled: !model.isStarting,
                onPick: { model.branch = .worktree }
            ) { EmptyView() }
            ControlRoomPlainLineField(
                text: model.branchName, placeholder: "", isEnabled: !model.isStarting, takesFocus: takesKeyboard == .branch,
                onFocused: { takesKeyboard = nil },
                // A name that is typed is for the worktree: it picks it.
                onChange: {
                    model.branchName = $0
                    model.branch = .worktree
                },
                onSubmit: start, onFocusChange: { focusChanged(.branch, $0) },
                label: ControlRoomText.newChatBranchName, font: Self.branchFont, textColor: Metrics.text
            )
            .modifier(ControlRoomCardFieldBox(hasKeyboard: focused == .branch, vertical: 4, horizontal: 8) { takesKeyboard = .branch })
            // Narrower only where the card is.
            .frame(maxWidth: Self.branchWidth)
            // A typed one can be longer than the field.
            .help(model.branchName)
        }
        if let note = row.note {
            Text(verbatim: note)
                .font(.system(size: 11))
                .foregroundStyle(Color(nsColor: Metrics.note))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, ControlRoomRadioLine<EmptyView>.indent)
        }
    }

    private var message: some View {
        ControlRoomCardMessage(
            text: model.message, placeholder: ControlRoomText.newChatMessageHint, label: ControlRoomText.newChatFirstMessage,
            isEnabled: !model.isStarting, onChange: { model.message = $0 }, onFocusChange: { messageHasKeyboard = $0 }
        )
        .modifier(ControlRoomCardFieldBox(hasKeyboard: messageHasKeyboard, vertical: 0, horizontal: 0))
    }

    /// Where the chat opens, under what went wrong.
    private var footer: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let error = model.error {
                ControlRoomCardError(text: error)
            }
            let isReading = model.saysReadingProject
            Text(verbatim: model.footer)
                .lineLimit(3)
                .truncationMode(.middle)
                // It keeps its lines, so the card does not jump with every ↑↓.
                .opacity(isReading ? 0 : 1)
                .accessibilityHidden(isReading)
                .overlay(alignment: .topLeading) {
                    // Whole, however short the sentence is.
                    if isReading { Text(verbatim: ControlRoomText.newChatReadingProject).fixedSize() }
                }
                .foregroundStyle(Color(nsColor: Metrics.note))
        }
        .font(.system(size: 12))
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func focusChanged(_ field: Field, _ hasKeyboard: Bool) {
        if hasKeyboard {
            focused = field
        } else if focused == field {
            focused = nil
        }
    }
}

/// The box of a card's field, `#26272D` with a `#3A3B42` line that is blue while the field has the keyboard, radius 8; a
/// click in its margins gives the field the keyboard.
struct ControlRoomCardFieldBox: ViewModifier {
    let hasKeyboard: Bool
    var vertical: CGFloat = 7
    var horizontal: CGFloat = 10
    var onClick: () -> Void = {}

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: ControlRoomChoiceMetrics.fieldRadius, style: .continuous)
        content
            .padding(.vertical, vertical)
            .padding(.horizontal, horizontal)
            .background {
                shape.fill(Color(nsColor: ControlRoomPickerMetrics.fieldBackground))
                    .onTapGesture(perform: onClick)
            }
            .overlay {
                shape.strokeBorder(Color(nsColor: hasKeyboard ? ControlRoomDialogCardMetrics.blue : ControlRoomPickerMetrics.fieldBorder), lineWidth: 1)
                    .allowsHitTesting(false)
            }
    }
}

/// One project of the New chat card: its tile, its name and its path. A click picks it; the keyboard stays in the
/// search, whose ↑↓ pick too.
private struct ControlRoomNewChatProjectRow: View {
    let project: NewChatProject
    let isPicked: Bool
    let isEnabled: Bool
    let onPick: () -> Void

    var body: some View {
        let path = PathText.abbreviated(project.path)
        Button(action: onPick) {
            HStack(spacing: 9) {
                ControlRoomTile(kind: .repository(project.name), size: 20)
                Text(verbatim: project.name)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color(nsColor: ControlRoomDialogCardMetrics.text))
                    .truncationMode(.middle)
                    .layoutPriority(1)
                Text(verbatim: path)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Color(nsColor: ControlRoomDialogCardMetrics.note))
                    .truncationMode(.middle)
                    // A name as long as the row leaves it this much: its first folders and its last.
                    .frame(minWidth: 160, alignment: .leading)
                Spacer(minLength: 0)
            }
            .lineLimit(1)
            .padding(.vertical, 6)
            .padding(.horizontal, 8)
            .background {
                if isPicked {
                    RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(nsColor: ControlRoomChoiceMetrics.picked))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(ControlRoomCardPressStyle())
        .focusable(false)
        .disabled(!isEnabled)
        .help(path)
        .accessibilityLabel("\(project.name), \(path)")
        .accessibilityAddTraits(isPicked ? [.isButton, .isSelected] : .isButton)
    }
}
