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

/// The New chat card (dialogs spec §4, artboard 0C; past chats spec §5, 0N) on the shell every card shares: the project,
/// the Mac, the agent, its account, in a repository the project folder or a worktree and its branch, and the first
/// message, then where the chat opens, Cancel and "Start chat ⌘↩". The search has the keyboard as it opens: ↑↓ move the
/// picked project there and what is typed picks its first match; Tab goes through the rest, where Space picks. Until a
/// start is over nothing here changes and Cancel is off; one that failed says why over the footer and leaves everything
/// as it was. What is typed lives in the model, in memory only.
struct ControlRoomNewChatCard: View {
    static let width: CGFloat = 700
    static let top: CGFloat = 60
    /// Three rows of projects, 32 pt each and 6 pt apart.
    static let projectsHeight: CGFloat = 3 * 32 + 2 * 6
    static let branchFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    /// What the branch a new one starts from takes at most.
    static let baseWidth: CGFloat = 200

    let model: NewChatModel
    let dialogs: ControlRoomDialogs

    /// What the card gives the keyboard back to: its one-line fields, which SwiftUI turns off as the chat starts and AppKit
    /// then takes the keyboard from, and the buttons that open a list.
    private enum Field: Equatable {
        case search, branch, list(BranchListRows.Kind)
    }

    @Environment(\.controlRoomNewChatSystem) private var system
    /// The one that has the keyboard.
    @State private var focused: Field?
    /// The one that is to take it.
    @State private var takesKeyboard: Field? = .search
    @State private var messageHasKeyboard = false
    /// The list of branches that is open over the card.
    @State private var list: BranchListRows.Kind?
    /// The repository's rows as last drawn: they stay while git is asked about the next project, so the card does not jump
    /// with every ↑↓. Nothing starts meanwhile.
    @State private var lastRepository: Repository?

    /// What Works in and Branch say of the picked project's checkout. Branches and a chat's title are for display only: the
    /// descriptions leave them out.
    struct Repository: Equatable, CustomStringConvertible, CustomReflectable {
        /// `nil` off a branch.
        var current: String?
        var place: ChatPlace
        var warning: String?
        var pick: BranchPick
        var base: String?
        var note: String?
        var isNoteWarning: Bool

        var description: String { "Repository" }
        var customMirror: Mirror { Mirror(self, children: ["place": place], displayStyle: .struct) }
    }

    private typealias Metrics = ControlRoomDialogCardMetrics

    var body: some View {
        ControlRoomDialogCard(
            label: ControlRoomText.newChatTitle, width: Self.width, top: Self.top,
            canDismiss: list != nil || !model.isStarting && model.message.isEmpty,
            onCancel: cancel, onConfirm: start,
            over: list.map { kind in AnyView(ControlRoomBranchList(model: model, kind: kind) { pick($0, in: kind) }.id(kind)) }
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
            if let repository {
                section(ControlRoomText.newChatWorksIn) { places(in: repository) }
                if repository.place == .worktree {
                    section(ControlRoomText.newChatBranch) { branch(in: repository) }
                }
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
        .onChange(of: repository, initial: true) {
            lastRepository = $1
            // Without its row it would be open unseen.
            if $1?.place != .worktree || list == .base && $1?.pick != .new { list = nil }
        }
        .onChange(of: model.project) { list = nil }
        .onChange(of: model.isStarting) { list = nil }
        .onChange(of: model.error) { _, error in
            if let error { AccessibilityNotification.Announcement(error).post() }
        }
    }

    // MARK: What its buttons do

    private var canStart: Bool {
        model.canStart && model.isPickShown
    }

    /// With a list open it closes that only.
    private func cancel() {
        guard list == nil else { return closeList() }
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
                // The branch's name and where it starts go once its worktree is made.
                let isGone = field == .branch || field == .list(.base)
                takesKeyboard = isGone && model.branchPick != .new ? .search : field
            }
        }
    }

    private func chooseFolder() {
        guard !model.isStarting else { return }
        Task {
            if let folder = await system.chooseFolder() { model.pick(folder: folder) }
        }
    }

    /// The link goes with its warning: pressed by its key, it leaves the keyboard to the branch's name.
    private func useWorktree(byKey: Bool) {
        model.place = .worktree
        if byKey, model.isInGit { takesKeyboard = .branch }
    }

    /// Opens the list of branches with what is known of them; git is asked once more meanwhile. Not on the last project's row,
    /// which stays while git is asked about the next.
    private func openList(_ kind: BranchListRows.Kind) {
        guard !model.isStarting, model.isCheckoutKnown, model.place == .worktree else { return }
        model.readBranches()
        list = kind
    }

    /// The button that opened the list gets the keyboard.
    private func closeList() {
        guard let kind = list else { return }
        list = nil
        takesKeyboard = .list(kind)
    }

    private func pick(_ row: BranchListRows.Row, in kind: BranchListRows.Kind) {
        switch kind {
        case .pick: model.branchPick = row.branch.map(BranchPick.existing) ?? .new
        case .base: model.baseBranch = row.branch
        }
        closeList()
    }

    // MARK: Its rows

    private func section(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ControlRoomNewChatCaption(title: title)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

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
        ControlRoomNewChatLink(title: ControlRoomText.newChatChooseFolder, isEnabled: !model.isStarting) { _ in chooseFolder() }
    }

    /// Chats start on this Mac only, so far; the other card adds a Mac, in place of this one.
    private var macs: some View {
        ControlRoomChoiceRow {
            let name = system.macName()
            ControlRoomChoiceCard(title: name, note: ControlRoomText.newChatThisMac(chats: model.liveChatCount), help: name, isPicked: true)
            ControlRoomChoiceCard(
                title: ControlRoomText.newChatOtherMacs, note: ControlRoomText.addMacLink, drawnNote: Self.addMacLink, isPicked: nil,
                isEnabled: !model.isStarting, onPick: dialogs.openAddMac
            )
        }
    }

    private static let addMacLink: AttributedString = {
        var link = AttributedString(ControlRoomText.addMacLink)
        link.foregroundColor = Color(nsColor: ControlRoomChoiceMetrics.link)
        return link
    }()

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
    private var repository: Repository? {
        guard model.isCheckoutKnown else { return lastRepository }
        guard model.isInGit else { return nil }
        let note = model.branchNote
        return Repository(
            current: model.currentBranch, place: model.place, warning: model.folderWarning, pick: model.branchPick,
            base: model.baseBranch ?? model.currentBranch, note: note?.text, isNoteWarning: note?.isWarning ?? false
        )
    }

    @ViewBuilder
    private func places(in repository: Repository) -> some View {
        ControlRoomChoiceRow {
            let drawn = ControlRoomText.newChatFolderNote(on: repository.current)
            let note = String(drawn.characters)
            ControlRoomChoiceCard(
                title: ControlRoomText.newChatFolder, note: note, drawnNote: drawn, help: note, isPicked: repository.place == .folder,
                isEnabled: !model.isStarting
            ) { model.place = .folder }
            ControlRoomChoiceCard(
                title: ControlRoomText.newChatWorktree, note: ControlRoomText.newChatWorktreeNote, isPicked: repository.place == .worktree,
                isEnabled: !model.isStarting
            ) { model.place = .worktree }
        }
        if let warning = repository.warning {
            // The link after the sentence, or under it where it does not fit.
            ControlRoomWrappingLayout(spacing: 4, rowSpacing: 0) {
                note(warning, isWarning: true)
                ControlRoomNewChatLink(
                    title: ControlRoomText.newChatUseWorktree, size: 12, margin: 4, isEnabled: !model.isStarting, action: useWorktree
                )
                .padding(.horizontal, -4)
            }
        }
    }

    /// "New branch", its name and where it starts, or the branch that exists; the two buttons open the list of branches.
    @ViewBuilder
    private func branch(in repository: Repository) -> some View {
        let isNew = repository.pick == .new
        HStack(spacing: 8) {
            listButton(.pick, label: ControlRoomText.newChatBranch, name: repository.pick.name ?? ControlRoomText.newChatNewBranch, isBranch: !isNew)
            if isNew {
                ControlRoomPlainLineField(
                    text: model.branchName, placeholder: "", isEnabled: !model.isStarting, takesFocus: takesKeyboard == .branch,
                    onFocused: { takesKeyboard = nil }, onChange: { model.branchName = $0 }, onSubmit: start,
                    onFocusChange: { focusChanged(.branch, $0) },
                    label: ControlRoomText.newChatBranchName, font: Self.branchFont, textColor: Metrics.text
                )
                .frame(minWidth: Self.fieldWidth(for: model.branchName))
                .modifier(ControlRoomCardFieldBox(hasKeyboard: focused == .branch) { takesKeyboard = .branch })
                // A typed one can be longer than the field.
                .help(model.branchName)
                Text(verbatim: ControlRoomText.newChatFrom)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Color(nsColor: Metrics.note))
                    .fixedSize()
                ControlRoomFittingWidth(maxWidth: Self.baseWidth) {
                    listButton(.base, label: ControlRoomText.newChatBaseLabel, name: ControlRoomText.newChatBase(repository.base), isBranch: true)
                }
                // Gets what the others leave, so a long one is cut before the new name is.
                .layoutPriority(1)
            }
        }
        .controlRoomCardAnchor()
        if let text = repository.note {
            note(text, isWarning: repository.isNoteWarning)
        }
    }

    /// The new branch's name whole, as far as it is no longer than the longest one Workdeck suggests.
    private static func fieldWidth(for name: String) -> CGFloat {
        let shown = String(name.prefix(GitCheckout.maxSuggestion)) as NSString
        // The field's own margins, 2 pt on either side.
        return ceil(shown.size(withAttributes: [.font: branchFont]).width) + 4
    }

    private func listButton(_ kind: BranchListRows.Kind, label: String, name: String, isBranch: Bool) -> some View {
        ControlRoomBranchButton(
            label: label, name: name, isBranch: isBranch, kind: kind, isEnabled: !model.isStarting, takesKeyboard: takesKeyboard == .list(kind),
            onTookKeyboard: { takesKeyboard = nil }, onFocusChange: { focusChanged(.list(kind), $0) }, action: { openList(kind) }
        )
    }

    /// The line under a choice: what it means, or in orange what speaks against it.
    private func note(_ text: String, isWarning: Bool) -> some View {
        Text(verbatim: text)
            .font(.system(size: 12))
            .foregroundStyle(Color(nsColor: isWarning ? ControlRoomChoiceMetrics.warning : Metrics.note))
            .fixedSize(horizontal: false, vertical: true)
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

/// A caption of the card and of its list: 11 pt capitals, `#8E8E93`; the secondary label color.
struct ControlRoomNewChatCaption: View {
    private static let color = ControlRoomDialogCardMetrics.color(0x8E, 0x8E, 0x93, light: .secondaryLabelColor)

    let title: String

    var body: some View {
        Text(verbatim: title.uppercased())
            .font(.system(size: 11, weight: .semibold))
            .tracking(0.66)
            .foregroundStyle(Color(nsColor: Self.color))
            .accessibilityLabel(title)
            .accessibilityAddTraits(.isHeader)
    }
}

/// One of the Branch row's buttons, which open the list of branches: what is picked and a chevron, before them the branch
/// symbol where the branch itself is picked. One that exists takes the row's width; its name is cut in the middle.
private struct ControlRoomBranchButton: View {
    /// What VoiceOver reads before the name.
    let label: String
    let name: String
    /// `false` for "New branch".
    let isBranch: Bool
    let kind: BranchListRows.Kind
    let isEnabled: Bool
    let takesKeyboard: Bool
    let onTookKeyboard: () -> Void
    let onFocusChange: (Bool) -> Void
    let action: () -> Void

    @State private var hasKeyboard = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: ControlRoomChoiceMetrics.fieldRadius, style: .continuous)
        Button(action: action) {
            HStack(spacing: 8) {
                if kind == .pick {
                    Image(systemName: "arrow.triangle.branch")
                        .font(.system(size: 12))
                        .foregroundStyle(Color(nsColor: ControlRoomDialogCardMetrics.note))
                }
                Text(verbatim: name)
                    .font(.system(size: kind == .pick ? 12.5 : 12, design: isBranch ? .monospaced : .default))
                    .foregroundStyle(Color(nsColor: ControlRoomDialogCardMetrics.text))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: kind == .pick && isBranch ? .infinity : nil, alignment: .leading)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Color(nsColor: ControlRoomPickerMetrics.title))
            }
            .padding(.vertical, 7)
            .padding(.horizontal, 10)
            .background(shape.fill(Color(nsColor: ControlRoomPickerMetrics.fieldBackground)))
            .overlay(shape.strokeBorder(Color(nsColor: ControlRoomPickerMetrics.fieldBorder), lineWidth: 1))
            .modifier(ControlRoomChoiceFocus(isOn: hasKeyboard, radius: ControlRoomChoiceMetrics.fieldRadius))
            .contentShape(shape)
        }
        .buttonStyle(ControlRoomCardPressStyle())
        .focusable(false)
        .disabled(!isEnabled)
        .fixedSize(horizontal: !isBranch, vertical: false)
        .help(isBranch ? name : "")
        .accessibilityHidden(true)
        .overlay {
            ControlRoomCardStop(
                label: "\(label), \(name)", isEnabled: isEnabled, takesKeyboard: takesKeyboard, onTookKeyboard: onTookKeyboard,
                onFocusChange: {
                    hasKeyboard = $0
                    onFocusChange($0)
                },
                action: action
            )
        }
    }
}

/// Gives its one view its own width, at most `maxWidth` and what is offered.
nonisolated private struct ControlRoomFittingWidth: Layout {
    let maxWidth: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let view = subviews.first else { return .zero }
        let width = min(view.sizeThatFits(.unspecified).width.rounded(.up), maxWidth, proposal.width ?? maxWidth)
        return view.sizeThatFits(ProposedViewSize(width: width, height: proposal.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

/// A link of the card, blue and lighter under the pointer, a stop of Tab. `action` hears whether a key or VoiceOver
/// pressed it: a click leaves the keyboard where it is.
private struct ControlRoomNewChatLink: View {
    let title: String
    var size: CGFloat = 12.5
    /// On either side, inside the line it has with the keyboard.
    var margin: CGFloat = 8
    let isEnabled: Bool
    let action: (_ byKey: Bool) -> Void

    @State private var hasKeyboard = false
    @State private var isHovered = false

    var body: some View {
        Button { action(false) } label: {
            Text(verbatim: title)
                .font(.system(size: size))
                .foregroundStyle(Color(nsColor: isHovered ? ControlRoomChoiceMetrics.linkHovered : ControlRoomChoiceMetrics.link))
                .padding(.vertical, 2)
                .padding(.horizontal, margin)
                .modifier(ControlRoomChoiceFocus(isOn: hasKeyboard, radius: 6))
                .contentShape(Rectangle())
        }
        .buttonStyle(ControlRoomCardPressStyle())
        .pointerStyle(.link)
        .focusable(false)
        .disabled(!isEnabled)
        .onHover { isHovered = $0 }
        .accessibilityHidden(true)
        .overlay {
            ControlRoomCardStop(label: title, isEnabled: isEnabled, onFocusChange: { hasKeyboard = $0 }, action: { action(true) })
        }
    }
}

/// The box of a card's field, `#26272D` with a `#3A3B42` line that is blue while the field has the keyboard, radius 8; a
/// click in its margins gives the field the keyboard.
struct ControlRoomCardFieldBox: ViewModifier {
    let hasKeyboard: Bool
    var vertical: CGFloat = 7
    var horizontal: CGFloat = 10
    var fill = ControlRoomPickerMetrics.fieldBackground
    var onClick: () -> Void = {}

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: ControlRoomChoiceMetrics.fieldRadius, style: .continuous)
        content
            .padding(.vertical, vertical)
            .padding(.horizontal, horizontal)
            .background {
                shape.fill(Color(nsColor: fill))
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
