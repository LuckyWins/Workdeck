import SwiftUI

/// The rows of the New chat card's list of branches (past chats spec §5, "The list"), the ones it starts on and those ↑↓
/// pass over, without their views.
nonisolated enum BranchListRows {
    enum Kind: Hashable, Sendable {
        /// The branch of the chat's worktree.
        case pick
        /// The branch a new one starts from.
        case base
    }

    /// The names are for display only; the descriptions leave them out.
    struct Row: Equatable, Sendable, Identifiable, CustomStringConvertible, CustomReflectable {
        let name: String
        var note = ""
        /// What a pick of it gives: `nil` for a new branch, and for the commit the project folder is at when no branch that is
        /// there names it.
        let branch: String?
        var isOffered = true
        let isPicked: Bool

        /// "New branch" and "detached HEAD" are no branch's name: git allows no space in one.
        var id: String { name }
        var description: String { "Row" }
        var customMirror: Mirror { Mirror(self, children: ["isOffered": isOffered, "isPicked": isPicked], displayStyle: .struct) }
    }

    /// "New branch" while nothing is searched, the branch open in the project folder (`current`, `nil` off a branch), then
    /// the others as they come, newest commit first. `picked` is the branch picked now, `nil` for the row that gives none.
    static func rows(_ branches: [GitBranch], current: String?, kind: Kind, picked: String?, query: String, now: Date) -> [Row] {
        let query = trimmed(query)
        let isShown = { (name: String) in query.isEmpty || name.localizedStandardContains(query) }
        let isNew = Row(name: ControlRoomText.newChatNewBranch, branch: nil, isPicked: picked == nil)
        let here = switch kind {
        case .pick:
            current.map { Row(name: $0, note: ControlRoomText.newChatBranchHere, branch: $0, isOffered: false, isPicked: picked == $0) }
        case .base:
            // By its name: the folder can leave the branch while the list is open.
            Row(name: ControlRoomText.newChatBase(current), note: ControlRoomText.newChatBranchCurrent,
                branch: branches.contains { $0.name == current } ? current : nil, isPicked: picked == nil || picked == current)
        }
        let others = branches.filter { $0.name != current && isShown($0.name) }.map { branch in
            let age = ControlRoomText.age(branch.committedAt, now: now)
            // Git refuses a second worktree for it, but a new branch can start from it.
            let refusal = kind == .base ? nil : branch.isInMainFolder ? ControlRoomText.newChatBranchInMain
                : branch.isWorktreeMissing ? ControlRoomText.newChatBranchMissing : nil
            let note = refusal ?? (kind == .pick && branch.worktree != nil ? ControlRoomText.newChatBranchWorktree(age) : age)
            return Row(name: branch.name, note: note, branch: branch.name, isOffered: refusal == nil, isPicked: picked == branch.name)
        }
        return (kind == .pick && query.isEmpty ? [isNew] : []) + [here].compactMap(\.self).filter { isShown($0.name) } + others
    }

    /// Where ↑↓ start and Return picks: the picked row, or in a search the branch of that very name, else its first match.
    static func start(in rows: [Row], query: String) -> Row.ID? {
        let query = trimmed(query).lowercased()
        let offered = rows.filter(\.isOffered)
        let start = offered.first { query.isEmpty ? $0.isPicked : $0.name.lowercased() == query }
        return (start ?? offered.first)?.id
    }

    /// The row `offset` rows from `id`, past those that cannot be picked, held at both ends.
    static func step(from id: Row.ID?, by offset: Int, in rows: [Row]) -> Row.ID? {
        let offered = rows.filter(\.isOffered)
        guard let index = offered.firstIndex(where: { $0.id == id }) else { return offered.first?.id }
        return offered[min(max(index + offset, 0), offered.count - 1)].id
    }

    private static func trimmed(_ query: String) -> String {
        query.trimmingCharacters(in: .whitespaces)
    }
}

/// The New chat card's list of branches over the card (0N): "Find a branch", then in the pick list "New branch", a line and
/// "BRANCHES YOU HAVE" over the branches, 8 at most before they scroll. Its search has the keyboard while it is open: ↑↓
/// move over what can be picked, Return, ⌘↩ and a click pick. Nothing moves under the pointer: it is as tall whatever a
/// search leaves, and what git tells while it is open shows the next time. Opened before git told of any branch, it keeps
/// room for 8 and takes in the first that come.
struct ControlRoomBranchList: View {
    static let rowHeight: CGFloat = 27
    static let spacing: CGFloat = 2
    static let mostRows = 8
    private static let captionHeight: CGFloat = 18
    /// The line between "New branch" and the branches, with its margins.
    private static let lineHeight: CGFloat = 11

    let model: NewChatModel
    let kind: BranchListRows.Kind
    let onPick: (BranchListRows.Row) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var query = ""
    /// The row ↑↓ moved to; `nil`: the one they start on.
    @State private var moved: BranchListRows.Row.ID?
    /// How many branches it had room for as it opened.
    @State private var opened = 0
    /// The branches it opened with, or the first that came.
    @State private var kept: Reading?

    /// The branches as git told of them. The names are for display only; the mirror leaves them out.
    private struct Reading: Equatable, CustomReflectable {
        var branches: [GitBranch]
        var current: String?

        var customMirror: Mirror { Mirror(self, children: ["branches": branches.count], displayStyle: .struct) }
    }

    private typealias Metrics = ControlRoomPickerMetrics

    var body: some View {
        let rows = rows(matching: query)
        let selected = selected(in: rows)
        let newBranch = kind == .pick ? rows.first { $0.branch == nil } : nil
        let branches = newBranch == nil ? rows : Array(rows.dropFirst())
        let height = height(for: max(opened, room))
        VStack(alignment: .leading, spacing: 0) {
            ControlRoomPlainLineField(
                text: query, placeholder: ControlRoomText.newChatFindBranch, isEnabled: true, takesFocus: true, onFocused: {},
                onChange: {
                    query = $0
                    moved = nil
                },
                onSubmit: pick, onFocusChange: { _ in }, label: ControlRoomText.newChatFindBranch, font: .systemFont(ofSize: 12.5),
                textColor: ControlRoomDialogCardMetrics.text, onMove: move
            )
            .modifier(ControlRoomCardFieldBox(hasKeyboard: true))
            .padding(.bottom, 6)
            VStack(alignment: .leading, spacing: Self.spacing) {
                if let newBranch {
                    row(newBranch, isSelected: newBranch.id == selected)
                    Rectangle()
                        .fill(Color(nsColor: Metrics.divider))
                        .frame(height: 1)
                        .padding(.horizontal, 4)
                        .frame(height: Self.lineHeight)
                        .accessibilityHidden(true)
                    ControlRoomNewChatCaption(title: ControlRoomText.newChatBranches)
                        .padding(.horizontal, 8)
                        .frame(height: Self.captionHeight)
                }
                ScrollViewReader { proxy in
                    ScrollView(.vertical) {
                        LazyVStack(alignment: .leading, spacing: Self.spacing) {
                            ForEach(branches) { row($0, isSelected: $0.id == selected) }
                            if let note = isUnread ? ControlRoomText.newChatBranchesNotRead : rows.isEmpty ? ControlRoomText.newChatNoBranchMatch : nil {
                                Text(verbatim: note)
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(Color(nsColor: ControlRoomDialogCardMetrics.note))
                                    .padding(.horizontal, 8)
                                    .frame(height: Self.rowHeight)
                            }
                        }
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .onChange(of: selected, initial: true) { _, selected in
                        if let selected { proxy.scrollTo(selected) }
                    }
                }
            }
            .frame(idealHeight: height, maxHeight: height, alignment: .top)
        }
        .padding(Metrics.padding)
        .background {
            let shape = RoundedRectangle(cornerRadius: Metrics.cornerRadius, style: .continuous)
            shape
                .fill(Color(nsColor: Metrics.background))
                .shadow(color: .black.opacity(colorScheme == .dark ? 0.6 : 0.22), radius: 30, y: 24)
            shape.strokeBorder(Color(nsColor: Metrics.border), lineWidth: 1)
        }
        // A click beside its rows reaches nothing under it.
        .contentShape(Rectangle())
        .onAppear { opened = room }
        .onChange(of: model.areBranchesRead == nil || model.branches.isEmpty ? nil : reading, initial: true) { kept = kept ?? $1 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(kind == .pick ? ControlRoomText.newChatBranch : ControlRoomText.newChatBaseLabel)
        .accessibilityAddTraits(.isModal)
    }

    private func row(_ row: BranchListRows.Row, isSelected: Bool) -> some View {
        ControlRoomBranchListRow(row: row, isMono: kind == .base || row.branch != nil, isSelected: isSelected) { onPick(row) }
    }

    // MARK: What it lists

    /// Git could not list the branches, and none are known from before.
    private var isUnread: Bool {
        model.areBranchesRead == false && model.branches.isEmpty
    }

    private var reading: Reading {
        kept ?? Reading(branches: model.branches, current: model.currentBranch)
    }

    private func rows(matching query: String) -> [BranchListRows.Row] {
        let reading = reading
        return BranchListRows.rows(
            reading.branches, current: kind == .pick && isUnread ? nil : reading.current, kind: kind,
            picked: kind == .pick ? model.branchPick.name : model.baseBranch, query: query, now: model.now
        )
    }

    /// How many branches it needs room for, searched or not.
    private var room: Int {
        guard model.areBranchesRead != nil else { return Self.mostRows }
        let count = rows(matching: "").count - (kind == .pick ? 1 : 0) + (isUnread ? 1 : 0)
        return min(max(count, 1), Self.mostRows)
    }

    /// What is under the search.
    private func height(for room: Int) -> CGFloat {
        let split = Self.rowHeight + Self.lineHeight + Self.captionHeight + 3 * Self.spacing
        return (kind == .pick ? split : 0) + CGFloat(room) * (Self.rowHeight + Self.spacing) - Self.spacing
    }

    // MARK: Its keys

    private func selected(in rows: [BranchListRows.Row]) -> BranchListRows.Row.ID? {
        rows.contains { $0.id == moved && $0.isOffered } ? moved : BranchListRows.start(in: rows, query: query)
    }

    private func move(by offset: Int) {
        let rows = rows(matching: query)
        moved = BranchListRows.step(from: selected(in: rows), by: offset, in: rows)
    }

    private func pick() {
        let rows = rows(matching: query)
        let selected = selected(in: rows)
        if let row = rows.first(where: { $0.id == selected }) { onPick(row) }
    }
}

/// A line of the list: a check when it is picked, its name and its note; dimmed when it cannot be picked. A click leaves
/// the keyboard in the search.
private struct ControlRoomBranchListRow: View {
    static let dimmed = 0.5

    let row: BranchListRows.Row
    let isMono: Bool
    /// ↑↓ are on it.
    let isSelected: Bool
    let onPick: () -> Void

    var body: some View {
        Button(action: onPick) {
            HStack(spacing: 8) {
                Text(verbatim: "✓")
                    .font(.system(size: 12))
                    .foregroundStyle(Color(nsColor: ControlRoomChoiceMetrics.link))
                    .opacity(row.isPicked ? 1 : 0)
                    .frame(width: 12)
                Text(verbatim: row.name)
                    .font(.system(size: 12.5, design: isMono ? .monospaced : .default))
                    .foregroundStyle(Color(nsColor: ControlRoomDialogCardMetrics.text))
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(verbatim: row.note)
                    .font(.system(size: 11))
                    .foregroundStyle(Color(nsColor: ControlRoomDialogCardMetrics.note))
                    .fixedSize()
            }
            .lineLimit(1)
            .padding(.horizontal, 8)
            .frame(height: ControlRoomBranchList.rowHeight)
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: ControlRoomPickerMetrics.rowRadius, style: .continuous)
                        .fill(Color(nsColor: ControlRoomPickerMetrics.selection))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(ControlRoomCardPressStyle())
        .focusable(false)
        .disabled(!row.isOffered)
        .opacity(row.isOffered ? 1 : Self.dimmed)
        .help(row.branch ?? "")
        .accessibilityLabel([row.name, row.note].filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityAddTraits(row.isPicked ? [.isButton, .isSelected] : .isButton)
    }
}
