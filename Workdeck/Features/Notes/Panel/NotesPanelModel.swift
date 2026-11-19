import AppKit
import Foundation
import Observation

/// A key the note field hands to the panel instead of handling it itself.
nonisolated enum PanelKey: Equatable, Sendable {
    case tab, space, returnKey, commandReturn, commandShiftReturn, up, down, commandD, commandZ, escape, backspace
    /// ⌘E and ⌘⌫ on the selected open row: edit, delete (row menu spec §2).
    case commandE, commandBackspace
}

/// What the panel shows: the note, the agent picker (spec §3.5), the folder prompt (§3.6) or a confirmation (§3.4).
enum PanelMode: Equatable {
    case typing
    case picker
    case folder(listID: String, listTitle: String)
    case confirmation(NotesConfirmation)
}

/// The small notch message after ↩ or ⌘↩: neutral, a gray badge with an SF Symbol (spec §3.4).
nonisolated struct NotesConfirmation: Equatable, Sendable {
    var symbol: String
    var title: String
    var subtitle: String
    /// The agent whose mark goes before the title of a hand-off.
    var mark: AgentKindChoice? = nil
}

/// The right column of an open item (spec §3.3).
nonisolated enum OpenItemDetail: Equatable, Sendable {
    /// The due date and the state it is drawn in (date colors spec §3).
    case due(String, state: DueState)
    /// "Claude · main · today 11:05": handed to an agent.
    case handedOff(String, agent: AgentKindChoice)
    /// "3 d": how long ago it was written.
    case age(String)
}

/// The quick notes panel's state and keys (quick notes spec §3). The views draw it; every key and click comes here.
///
/// The note's text lives in `draft` only while the panel shows it: it is never logged or stored (spec §8).
@Observable
final class NotesPanelModel {
    static let accessHint = "Workdeck needs access to Reminders"
    static let remindersPrivacyURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Reminders")!
    static let copyCommandHint = "Copy the command to run it yourself"

    @ObservationIgnored let controller: NotesController
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored let calendar: Calendar
    @ObservationIgnored private let confirmationDuration: Duration
    @ObservationIgnored private let openURL: (URL) -> Void
    @ObservationIgnored private let copy: (String) -> Void
    /// Closes the panel: Esc, after a confirmation, "Later" in the folder prompt.
    @ObservationIgnored var onClose: (() -> Void)?
    /// A confirmation showed; true when it closes the panel afterwards (the keyboard can go back to the user's app).
    @ObservationIgnored var onConfirm: ((Bool) -> Void)?
    /// Runs the folder chooser ("Choose Other Folder…"); the presenter keeps the panel open meanwhile.
    @ObservationIgnored var chooseFolderWithPanel: (() async -> String?)?

    var draft = NoteDraft(text: "", project: nil) {
        didSet { refreshDerived() }
    }
    private(set) var mode = PanelMode.typing
    /// The lists a `#…` query matches; empty while none is typed or none matches.
    private(set) var matches: [ReminderListInfo] = []
    /// The name of the "Create list" row, the only row when a one-word query matches no list.
    private(set) var createListTitle: String?
    /// Gray completion after the caret: what Tab would complete.
    private(set) var ghost: String?
    private(set) var parsedDate: ParsedDate?
    /// The state the typed date is tinted in (date colors spec §3); nil without a date.
    var parsedDateState: DueState? {
        parsedDate.map { NotesDateText.state(of: $0.date, hasTime: $0.hasTime, now: now(), calendar: calendar) }
    }
    /// The selected row of what is listed: list matches, open items, agents or folders.
    var selectedRow: Int?
    /// The last save found no access to Reminders.
    private(set) var needsAccess = false
    /// A save or a hand-off is running: ↩, ⌘↩, ⌘⇧↩ and picks wait for it.
    private(set) var isBusy = false
    /// The picker's rows: every agent, then "Change Folder…".
    private(set) var pickerAgents: [AgentDestination] = []
    /// What the picker's note goes to now, for the checkmark and the folder.
    private(set) var pickerCurrent = AgentDestination.standard
    private(set) var folderSuggestions: [FolderCandidate] = []
    /// The folder prompt follows a save that just happened ("Saved to …").
    private(set) var folderNoteWasSaved = false
    /// The folder prompt came from "Change Folder…": the list may have a folder already.
    private(set) var folderIsChange = false
    /// A confirmation that waits for the user instead of closing on its own (a command to copy).
    private(set) var confirmationStays = false
    /// Open items just ticked, oldest first: they stay in the list crossed out for `doneUndoDelay` before the tick
    /// is written to Reminders, and ⌘Z or another click takes it back meanwhile.
    private(set) var pendingDone: [ReminderItem] = []
    /// The Done section under the open items is expanded; kept while Workdeck runs.
    var isDoneShown = false
    /// The open note being edited in the line (row menu spec §3); nil while typing a new one.
    private(set) var editing: ReminderItem?
    /// Open items just deleted, waiting `doneUndoDelay` like a tick before they leave Reminders (row menu spec §6).
    private(set) var pendingDelete: [ReminderItem] = []
    /// The open or done row the pointer has rested on for `hoverDelay`: shown whole (long rows spec §3).
    private(set) var hoverExpandedID: String?
    /// The row the pointer is over, as `RowHover` counts it: the row's hover background and "Give to agent".
    private(set) var hoveredRowID: String?

    /// The matches a chip came from: Tab after a commit moves to the next one.
    @ObservationIgnored private var cycleMatches: [ReminderListInfo] = []
    /// The open item the picker is for; nil for the typed note.
    @ObservationIgnored private var pickerItem: ReminderItem?
    @ObservationIgnored private var folderItem: ReminderItem?
    @ObservationIgnored private(set) var confirmationClosesPanel = false
    /// Set on each opening: a save comes back to the line instead of closing the panel (polish batch spec §4.3).
    @ObservationIgnored var returnsAfterSave = false
    /// The confirmation shown is a save's that leads back to the line: typing ends it at once.
    @ObservationIgnored private var confirmationReturnsToLine = false
    @ObservationIgnored private var confirmationTask: Task<Void, Never>?
    @ObservationIgnored private let doneUndoDelay: Duration
    @ObservationIgnored private var pendingDoneTasks: [String: Task<Void, Never>] = [:]
    /// When each waiting tick was made, by the wall clock: the row's ring counts its undo time down.
    @ObservationIgnored private var pendingDoneSince: [String: Date] = [:]
    @ObservationIgnored private var pendingDeleteTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var pendingDeleteSince: [String: Date] = [:]
    /// The panel is on screen (between `opened()` and `closed()`).
    @ObservationIgnored private var isShown = false
    /// Between `willClose()` and `closed()`: what the panel shows stays as it is.
    @ObservationIgnored private var isClosing = false
    /// A failure that happened while the panel was closed, shown when it opens.
    @ObservationIgnored private var noticeOnOpen: NotesConfirmation?
    /// What the line held when Edit was chosen; it comes back when the edit ends.
    @ObservationIgnored private var editKeptDraft: NoteDraft?
    @ObservationIgnored private var rowHover = RowHover()
    @ObservationIgnored private let hoverDelay: Duration
    @ObservationIgnored private let pointerLocation: () -> CGPoint
    @ObservationIgnored private var hoverTask: Task<Void, Never>?
    /// The line as Edit built it: a Return on it unchanged writes nothing.
    @ObservationIgnored private var editBuiltDraft: NoteDraft?
    /// The date phrase Edit appended; left as it is, the reminder keeps its exact due date.
    @ObservationIgnored private var editPhrase: String?

    init(
        controller: NotesController,
        now: @escaping () -> Date,
        calendar: Calendar = .autoupdatingCurrent,
        confirmationDuration: Duration = .seconds(2),
        doneUndoDelay: Duration = .seconds(4),
        hoverDelay: Duration = .milliseconds(400),
        pointerLocation: @escaping () -> CGPoint = { NSEvent.mouseLocation },
        openURL: @escaping (URL) -> Void = { _ = NSWorkspace.shared.open($0) },
        copy: @escaping (String) -> Void = { value in
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(value, forType: .string)
        }
    ) {
        self.controller = controller
        self.now = now
        self.calendar = calendar
        self.confirmationDuration = confirmationDuration
        self.doneUndoDelay = doneUndoDelay
        self.hoverDelay = hoverDelay
        self.pointerLocation = pointerLocation
        self.openURL = openURL
        self.copy = copy
    }

    deinit {
        confirmationTask?.cancel()
        hoverTask?.cancel()
        for task in pendingDoneTasks.values {
            task.cancel()
        }
        for task in pendingDeleteTasks.values {
            task.cancel()
        }
    }

    // MARK: Opening and closing

    /// The panel is about to show, before its first frame: back to the note, or to a notice from while it was closed,
    /// so the panel grows into it instead of morphing (notes polish spec §4).
    func willOpen() {
        resetTransientState()
        isShown = true
        if let notice = noticeOnOpen {
            noticeOnOpen = nil
            confirm(notice, closesPanel: false)
        }
    }

    /// The panel opened: back to the note (kept from last time unless it was saved), lists and open items read again.
    func opened() async {
        if !isShown {
            willOpen()
        }
        // A refusal is remembered by Reminders: the hint shows again without another failed save.
        controller.updateAccess()
        needsAccess = controller.access == .denied
        refreshDerived()
        await controller.reload()
        refreshDerived()
    }

    /// The panel started drawing back into the notch: it keeps showing what it shows until `closed()`, once the
    /// window is gone (notes polish spec §5). A failure meanwhile waits for the next opening.
    func willClose() {
        isShown = false
        isClosing = true
    }

    /// The panel closed (Esc, a click outside, the key): whatever was in progress is dropped, the typed text stays.
    /// Ticks still waiting for their undo time are written now.
    func closed() {
        isShown = false
        isClosing = false
        resetTransientState()
        if isEditing {
            endEdit()
        }
        let done = pendingDone.map(\.id)
        let deleted = pendingDelete.map(\.id)
        guard !done.isEmpty || !deleted.isEmpty else { return }
        Task { [weak self] in
            for id in done {
                await self?.commitDone(id)
            }
            for id in deleted {
                await self?.commitDelete(id)
            }
        }
    }

    private func resetTransientState() {
        controller.failedCommand = nil
        confirmationTask?.cancel()
        confirmationTask = nil
        confirmationStays = false
        mode = .typing
        selectedRow = nil
        needsAccess = false
        pickerItem = nil
        folderItem = nil
        cycleMatches = []
        // The panel opens under a resting pointer: the row that appears under it is not hovered until it moves.
        keyboardTookOver()
    }

    // MARK: Text

    /// Every edit of the field comes here. Typing right after a chip puts a space between them; a newline (pasted)
    /// becomes a space: the note is one line.
    func textChanged(_ text: String) {
        var text = text.replacingOccurrences(of: "\r\n", with: " ").replacingOccurrences(of: "\n", with: " ")
        guard text != draft.text else { return }
        let old = draft.text
        if let chip = draft.project?.range, chip.upperBound == old.endIndex, text.hasPrefix(old), text.count > old.count,
           let first = text.dropFirst(old.count).first, !first.isWhitespace {
            text = old + " " + text.dropFirst(old.count)
        }
        cycleMatches = []
        draft.textChanged(to: text)
        if !isListOpen {
            selectedRow = nil
        }
    }

    /// The field takes no edits while a save or a hand-off runs: the saved note leaves the field when it is done, and
    /// what was typed meanwhile would go with it.
    var acceptsTyping: Bool { !isBusy }

    var hasText: Bool {
        !draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The `#` list is under the line: matches, or the "Create list" row.
    var isListOpen: Bool {
        !matches.isEmpty || createListTitle != nil
    }

    /// The `#…` the field tints: only while its list is open. Once it closes, the text stays as written and reads as
    /// plain text (`#1 check staging`).
    var tintedQuery: Range<String.Index>? {
        isListOpen ? draft.query()?.range : nil
    }

    private func refreshDerived() {
        // Typing filters, edits or restores the rows under a resting pointer: hover counts again once it moves.
        keyboardTookOver()
        let wasOpen = isListOpen
        let oldMatches = matches.map(\.id)
        parsedDate = draft.text.isEmpty ? nil : lineDate()
        if let query = draft.query() {
            let found = ListMatcher.matches(query.text, in: controller.lists, recent: controller.settings.recentListIDs)
            matches = found
            ghost = found.isEmpty ? nil : ListMatcher.commonPrefix(of: found, typed: query.text).map { String($0.dropFirst(query.text.count)) }
            // A query that matches nothing offers "Create list" while it is one word; typing on past it closes the list,
            // and the `#…` stays in the title as written (`fix issue #123 today`).
            let isOneWord = !query.text.isEmpty && !query.text.contains(where: \.isWhitespace)
            createListTitle = found.isEmpty && isOneWord ? query.text : nil
        } else {
            matches = []
            ghost = nil
            createListTitle = nil
        }
        if isListOpen {
            let rows = max(matches.count, 1)
            if !wasOpen || oldMatches != matches.map(\.id) || (selectedRow ?? 0) >= rows {
                selectedRow = 0
            }
        } else if wasOpen {
            selectedRow = nil
        }
    }

    // MARK: Keys

    /// A key that needs no waiting: the answer (true = consumed), or nil when `handle(_:)` must run it.
    func handleImmediately(_ key: PanelKey) -> Bool? {
        switch mode {
        case .confirmation:
            if key == .escape {
                finishConfirmation()
            }
            return true
        case .picker:
            switch key {
            case .escape:
                mode = .typing
                pickerItem = nil
                selectedRow = nil
                refreshDerived()
            case .up, .down:
                move(key, rows: pickerAgents.count + 1, allowsNone: false)
            case .returnKey, .commandReturn:
                return isBusy ? true : nil
            default:
                break
            }
            return true
        case .folder:
            switch key {
            case .escape:
                // "Later": the note stays saved. The panel closes as the prompt it shows (notes polish spec §5).
                onClose?()
                guard !isClosing else { return true }
                folderItem = nil
                mode = .typing
                selectedRow = nil
            case .up, .down:
                move(key, rows: folderSuggestions.count + 1, allowsNone: false)
            case .returnKey, .commandReturn:
                return isBusy ? true : nil
            default:
                break
            }
            return true
        case .typing:
            return typingKey(key)
        }
    }

    /// Handles a key, waiting for a save or a hand-off it starts. True when the key was consumed.
    func handle(_ key: PanelKey) async -> Bool {
        if let consumed = handleImmediately(key) {
            return consumed
        }
        switch (mode, key) {
        case (.typing, .returnKey):
            await perform { self.isEditing ? await self.saveEdit(handingOff: false) : await self.saveTypedNote() }
        case (.typing, .commandReturn):
            await perform { self.isEditing ? await self.saveEdit(handingOff: true) : await self.handOffSelectionOrText() }
        case (.typing, .commandD):
            if let item = selectedItem {
                await toggleDone(item)
            }
        case (.picker, _):
            if let row = selectedRow, pickerAgents.indices.contains(row) {
                await pickAgent(pickerAgents[row])
            } else {
                await changeFolder()
            }
        case (.folder, _):
            if let row = selectedRow, folderSuggestions.indices.contains(row) {
                await pickFolder(folderSuggestions[row].path)
            } else {
                await chooseOtherFolder()
            }
        default:
            break
        }
        return true
    }

    private func typingKey(_ key: PanelKey) -> Bool? {
        // Keys that edit the note wait with the field (`acceptsTyping`).
        if isBusy, [.tab, .space, .backspace].contains(key) {
            return true
        }
        switch key {
        case .tab:
            return tab()
        case .space:
            // Space commits only an exact, unambiguous name; otherwise it is typed.
            guard isListOpen, draft.query() != nil else { return false }
            var committed = draft
            committed.apply(.space(lists: controller.lists))
            guard committed.query() == nil, committed.project != nil else { return false }
            cycleMatches = matches
            draft = committed
            return true
        case .backspace:
            guard let chip = draft.project?.range, chip.upperBound == draft.text.endIndex, draft.query() == nil else { return false }
            cycleMatches = []
            draft.apply(.backspaceAfterChip)
            return true
        case .up, .down:
            if isEditing, !isListOpen {
                return true   // the rows are hidden while a note is edited
            }
            if isListOpen {
                move(key, rows: max(matches.count, 1), allowsNone: false)
            } else {
                move(key, rows: rows.count, allowsNone: true)
                keyboardTookOver()
            }
            return true
        case .escape:
            if isEditing {
                endEdit()   // the panel stays: a second Esc closes it
            } else {
                onClose?()
            }
            return true
        case .commandShiftReturn:
            if !isBusy {
                openPicker()
            }
            return true
        case .commandD:
            return isBusy || selectedItem == nil ? true : nil
        case .commandZ:
            // The last tick or deletion, while it can still be taken back; otherwise the field undoes its typing.
            let tick = pendingDone.last.map { ($0.id, pendingDoneSince[$0.id] ?? .distantPast) }
            let deletion = pendingDelete.last.map { ($0.id, pendingDeleteSince[$0.id] ?? .distantPast) }
            switch (tick, deletion) {
            case let (tick?, deletion?):
                if deletion.1 >= tick.1 { cancelPendingDelete(deletion.0) } else { cancelPendingDone(tick.0) }
            case let (tick?, nil):
                cancelPendingDone(tick.0)
            case let (nil, deletion?):
                cancelPendingDelete(deletion.0)
            case (nil, nil):
                return false
            }
            return true
        case .commandE:
            if !isBusy, let item = selectedItem, allowsMenu(for: item) {
                startEdit(item)
            }
            return true
        case .commandBackspace:
            // A selected row takes ⌘⌫ even when it cannot be deleted (done, crossed out): the typed text is not wiped.
            guard let item = selectedItem else { return false }
            if allowsMenu(for: item) {
                delete(item)
            }
            return true
        case .returnKey:
            // While the `#` list is open, ↩ takes the selected row and the note stays: the next ↩ saves it (a new
            // list is created then).
            if !isBusy, takeSelectedListRow() {
                return true
            }
            return isBusy ? true : nil
        case .commandReturn:
            return isBusy ? true : nil
        }
    }

    /// Turns the "Create list" row into the chip while it is the only row; false when it is not shown.
    private func takeCreateListRow() -> Bool {
        guard isListOpen, draft.query() != nil, matches.isEmpty, let title = createListTitle else { return false }
        cycleMatches = []
        draft.apply(.createList(title))
        return true
    }

    /// Turns the selected row of the open `#` list (the first when none is selected) into the chip; false while the
    /// list is closed.
    private func takeSelectedListRow() -> Bool {
        if takeCreateListRow() {
            return true
        }
        guard isListOpen, draft.query() != nil, !matches.isEmpty else { return false }
        let row = selectedRow.flatMap { matches.indices.contains($0) ? $0 : nil } ?? 0
        pickList(matches[row])
        return true
    }

    /// Tab, as in a terminal (spec §3.2). Not consumed outside a `#…` and without a chip to cycle.
    private func tab() -> Bool {
        if isListOpen, draft.query() != nil {
            if takeCreateListRow() {
                return true
            }
            let used = matches
            let selected = selectedRow.flatMap { used.indices.contains($0) ? used[$0] : nil }
            draft.apply(.tab(selected: selected, matches: used))
            if draft.query() == nil, draft.project != nil {
                cycleMatches = used
            }
            return true
        }
        if draft.project != nil, draft.query() == nil, !cycleMatches.isEmpty {
            let cycle = cycleMatches
            draft.apply(.tab(selected: nil, matches: cycle))
            cycleMatches = cycle
            return true
        }
        return false
    }

    /// ↑↓: within the rows; open items may have none selected (⌘↩ then acts on the text).
    private func move(_ key: PanelKey, rows: Int, allowsNone: Bool) {
        guard rows > 0 else {
            selectedRow = nil
            return
        }
        switch (key, selectedRow) {
        case (.down, nil):
            selectedRow = 0
        case let (.down, row?):
            selectedRow = min(row + 1, rows - 1)
        case (.up, 0?) where allowsNone:
            selectedRow = nil
        case let (.up, row?):
            selectedRow = max(row - 1, 0)
        default:
            break
        }
    }

    /// One save or hand-off at a time: a double ↩ must not save the note twice.
    private func perform(_ action: () async -> Void) async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        await action()
    }

    // MARK: The `#` list

    /// A click on a list row.
    func pickList(_ list: ReminderListInfo) {
        let used = matches
        draft.apply(.pick(list))
        cycleMatches = used
    }

    /// A click on the "Create list" row.
    func pickCreateList() {
        guard let title = createListTitle else { return }
        cycleMatches = []
        draft.apply(.createList(title))
    }

    // MARK: Open items

    /// The open items, filtered by the typed text and limited to the project (a chip, or `#name` typed exactly).
    var visibleItems: [ReminderItem] {
        filtered(controller.openItems)
    }

    /// The Done section's items, filtered as the open items are.
    var visibleDoneItems: [ReminderItem] {
        filtered(controller.doneItems)
    }

    /// What ↑↓ move through: the open items, then the done ones while the Done section is expanded.
    var rows: [ReminderItem] {
        isDoneShown ? visibleItems + visibleDoneItems : visibleItems
    }

    /// Ticked: completed in Reminders, or waiting for its undo time.
    func isDone(_ item: ReminderItem) -> Bool {
        item.completed != nil || pendingDone.contains { $0.id == item.id }
    }

    func isPendingDone(_ item: ReminderItem) -> Bool {
        pendingDone.contains { $0.id == item.id }
    }

    private func filtered(_ items: [ReminderItem]) -> [ReminderItem] {
        if let project = draft.project, project.listID == nil {
            return []   // a list that does not exist yet has no items
        }
        var listID = draft.project?.listID
        var removals: [Range<String.Index>] = []
        if let chip = draft.project?.range, chip.upperBound <= draft.text.endIndex {
            removals.append(chip)
        }
        if let query = draft.query() {
            removals.append(query.range)
            if let exact = ListMatcher.exactMatch(query.text, in: controller.lists) {
                listID = exact.id
            }
        }
        var remaining = ""
        var cursor = draft.text.startIndex
        for range in removals.sorted(by: { $0.lowerBound < $1.lowerBound }) where range.lowerBound >= cursor {
            remaining += draft.text[cursor..<range.lowerBound] + " "
            cursor = range.upperBound
        }
        remaining += draft.text[cursor...]
        // Each typed word must appear in the note's title or in its list's title (`workdeck staging`).
        let words = remaining.split(whereSeparator: \.isWhitespace).map(String.init)
        let listTitles = Dictionary(controller.lists.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
        return items.filter { item in
            guard listID == nil || item.listID == listID else { return false }
            let listTitle = listTitles[item.listID] ?? ""
            return words.allSatisfy { word in
                Self.contains(item.title, word) || Self.contains(listTitle, word)
            }
        }
    }

    private static func contains(_ text: String, _ word: String) -> Bool {
        text.range(of: word, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }

    /// The open items show under an empty field, and under typed text while some match it.
    var showsOpenItems: Bool {
        mode == .typing && !isListOpen && !isEditing && (draft.text.isEmpty || !visibleItems.isEmpty || !visibleDoneItems.isEmpty)
    }

    var selectedItem: ReminderItem? {
        guard mode == .typing, !isListOpen, !isEditing, let row = selectedRow else { return nil }
        let items = rows
        return items.indices.contains(row) ? items[row] : nil
    }

    /// ⌘D or the circle: an open item is ticked after `doneUndoDelay` (crossed out meanwhile, see `pendingDone`); a
    /// tick still waiting is taken back; a done item is open again at once.
    func toggleDone(_ item: ReminderItem) async {
        // The ring of a waiting deletion takes it back, as it does for a waiting tick.
        if isPendingDelete(item) {
            cancelPendingDelete(item.id)
            return
        }
        if isPendingDone(item) {
            cancelPendingDone(item.id)
            return
        }
        if item.completed != nil {
            await controller.markUndone(item)
            clampSelection()
            return
        }
        pendingDone.append(item)
        pendingDoneSince[item.id] = Date()
        let delay = doneUndoDelay
        pendingDoneTasks[item.id] = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self?.commitDone(item.id)
        }
    }

    /// Shows or hides the Done section; a selection inside it goes with it.
    func toggleDoneSection() {
        isDoneShown.toggle()
        clampSelection()
    }

    private func cancelPendingDone(_ id: String) {
        pendingDoneTasks.removeValue(forKey: id)?.cancel()
        pendingDoneSince[id] = nil
        pendingDone.removeAll { $0.id == id }
    }

    /// When a waiting tick was made; nil for any other item.
    func pendingDoneStart(of item: ReminderItem) -> Date? {
        isPendingDone(item) ? pendingDoneSince[item.id] : nil
    }

    /// How much of the undo time is left at `date` for a tick made at `start`: 1 just after the tick, 0 once it is
    /// written.
    func undoTimeLeft(since start: Date, at date: Date) -> Double {
        let total = Double(doneUndoDelay.components.seconds) + Double(doneUndoDelay.components.attoseconds) / 1e18
        guard total > 0 else { return 0 }
        return min(1, max(0, 1 - date.timeIntervalSince(start) / total))
    }

    /// Writes a waiting tick to Reminders; the item moves from the open items to the Done section.
    private func commitDone(_ id: String) async {
        guard let index = pendingDone.firstIndex(where: { $0.id == id }) else { return }
        let item = pendingDone.remove(at: index)
        pendingDoneTasks.removeValue(forKey: id)?.cancel()
        pendingDoneSince[id] = nil
        await controller.markDone(item)
        clampSelection()
    }

    private func clampSelection() {
        guard let row = selectedRow, mode == .typing, !isListOpen else { return }
        let count = rows.count
        selectedRow = count == 0 ? nil : min(row, count - 1)
    }

    /// "Done 2 h ago", "Done now": when a done item was ticked.
    func doneDetail(of item: ReminderItem) -> String {
        guard let completed = item.completed else { return "" }
        let age = NotesDateText.age(since: completed, now: now())
        return age == "now" ? "Done now" : "Done \(age) ago"
    }

    // MARK: Expanding

    /// Shown whole instead of two lines: the selected row, or the one the pointer rested on (long rows spec §3).
    func isExpanded(_ item: ReminderItem) -> Bool {
        item.id == selectedItem?.id || item.id == hoverExpandedID
    }

    /// The pointer is over the row and counts (not a row that slid under a resting pointer after ↑↓).
    func isHovered(_ item: ReminderItem) -> Bool {
        item.id == hoveredRowID
    }

    /// The pointer is over `item`'s row (its `onContinuousHover`): it expands after `hoverDelay` if it stays.
    func pointer(over item: ReminderItem) {
        if rowHover.pointer(over: item.id, at: pointerLocation()) {
            hoverChanged()
        }
    }

    func pointerLeft(_ item: ReminderItem) {
        if rowHover.pointerLeft(item.id) {
            hoverChanged()
        }
    }

    /// ↑↓ moved through the rows: a pointer resting over the list stops counting until it moves.
    private func keyboardTookOver() {
        rowHover.keyboardMoved(pointer: pointerLocation())
        hoverChanged()
    }

    private func hoverChanged() {
        if hoveredRowID != rowHover.hoveredID {
            hoveredRowID = rowHover.hoveredID
        }
        hoverTask?.cancel()
        hoverTask = nil
        if hoverExpandedID != nil {
            hoverExpandedID = nil
        }
        guard let id = rowHover.hoveredID else { return }
        let delay = hoverDelay
        hoverTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self, self.rowHover.hoveredID == id else { return }
            self.hoverExpandedID = id
        }
    }

    // MARK: Row menu

    var isEditing: Bool {
        editing != nil
    }

    /// The row menu, ⌘E and ⌘⌫ are for open notes only: not done ones, not ones waiting to be ticked or deleted, and
    /// not while another is edited (row menu spec §2).
    func allowsMenu(for item: ReminderItem) -> Bool {
        mode == .typing && !isBusy && !isEditing && item.completed == nil && !isPendingDone(item) && !isPendingDelete(item)
    }

    /// Puts the note back in the line: its title, its list as the chip, its due date as text (row menu spec §3). The
    /// line typed so far is kept aside.
    func startEdit(_ item: ReminderItem) {
        guard allowsMenu(for: item) else { return }
        var text = item.title
        var chip: (Int, Int, String)?
        if let list = list(withID: item.listID) {
            text += " "
            let start = text.utf8.count
            text += list.title
            chip = (start, text.utf8.count, list.id)
        }
        var phrase: String?
        if let due = item.due, !item.repeats {
            let written = EditDatePhrase.phrase(for: due, hasTime: item.hasDueTime, now: now(), calendar: calendar)
            text += " " + written
            phrase = written
        }
        var built = NoteDraft(text: text, project: nil)
        if let (start, end, listID) = chip {
            let lower = text.utf8.index(text.startIndex, offsetBy: start)
            let upper = text.utf8.index(text.startIndex, offsetBy: end)
            built.project = ProjectToken(range: lower..<upper, listID: listID, newListTitle: nil)
        }
        built.ignoredDatePhrases = NoteDateParser.phrases(in: item.title, now: now(), calendar: calendar)
        editKeptDraft = draft
        editBuiltDraft = built
        editPhrase = phrase
        editing = item
        cycleMatches = []
        selectedRow = nil
        draft = built
    }

    /// The line's date. While editing, the phrase Edit appended, still as written, is the reminder's own due date at
    /// its exact place: the parser would move an overdue date forward or join it with title words (row menu spec §3).
    private func lineDate() -> ParsedDate? {
        // A repeating reminder keeps its dates: a typed one would not be saved, so it is not shown either.
        if editing?.repeats == true {
            return nil
        }
        if let item = editing, let phrase = editPhrase, let due = item.due,
           let range = draft.text.range(of: phrase, options: .backwards) {
            return ParsedDate(range: range, date: due, hasTime: item.hasDueTime)
        }
        return draft.date(now: now(), calendar: calendar)
    }

    /// The edit ends, saved or not: the line typed before it comes back.
    private func endEdit() {
        guard editing != nil else { return }
        editing = nil
        editPhrase = nil
        editBuiltDraft = nil
        let kept = editKeptDraft ?? NoteDraft(text: "", project: nil)
        editKeptDraft = nil
        cycleMatches = []
        selectedRow = nil
        draft = kept
    }

    /// ↩ (or ⌘↩, then the hand-off) during an edit: the same reminder takes the line's title, date and list. An
    /// untouched line writes nothing.
    /// The edit started from the list, so ↩ comes back to the line with the list however the panel opened (polish
    /// batch spec §4.3); the hand-off still closes it.
    private func saveEdit(handingOff: Bool) async {
        guard let item = editing else { return }
        if let built = editBuiltDraft, draft.text == built.text, draft.project == built.project {
            endEdit()
            if handingOff {
                await start(item, savedNow: false)
            } else {
                // Nothing to write, but it reads as a save: a second ↩ must not save the line that came back.
                let listTitle = list(withID: item.listID)?.title ?? NotesController.unknownListTitle
                confirm(NotesConfirmation(symbol: "checkmark", title: "Saved · \(listTitle)", subtitle: remindsText(item)), closesPanel: false, returnsToLine: true)
            }
            return
        }
        guard hasText else { return }
        commitOpenList()
        let date = lineDate()
        let title = draft.title(removing: date?.range)
        let due: ReminderDueChange
        if item.repeats {
            due = .keep
        } else if let date {
            let untouched = editPhrase.map { String(draft.text[date.range]) == $0 } == true && date.date == item.due
            due = untouched ? .keep : .set(date)
        } else {
            due = item.due == nil ? .keep : .remove
        }
        switch await controller.saveEdit(item, title: title, due: due, project: draft.project) {
        case let .saved(saved, listTitle):
            needsAccess = false
            // The panel may have closed meanwhile and ended the edit already.
            if editing?.id == item.id {
                endEdit()
            }
            if handingOff {
                await start(saved, savedNow: true)
            } else {
                confirm(NotesConfirmation(symbol: "checkmark", title: "Saved · \(listTitle)", subtitle: remindsText(saved)), closesPanel: false, returnsToLine: true)
            }
        case .needsAccess:
            needsAccess = true
        case let .failed(reason):
            if reason == NotesController.goneReason, editing?.id == item.id {
                // Deleted or completed elsewhere: the line stays as a new note, and what was typed before comes back
                // once that one is saved (nothing lost, spec §3).
                editing = nil
                editPhrase = nil
                editBuiltDraft = nil
            }
            confirm(NotesConfirmation(symbol: "exclamationmark", title: "Couldn't save", subtitle: reason), closesPanel: false)
        }
    }

    /// Copy: the note's title on the clipboard (row menu spec §5).
    func copy(_ item: ReminderItem) {
        copy(item.title)
        confirm(NotesConfirmation(symbol: "doc.on.doc", title: "Copied", subtitle: ""), closesPanel: false)
    }

    /// Move to List (row menu spec §4).
    func move(_ item: ReminderItem, to list: ReminderListInfo) async {
        guard allowsMenu(for: item), list.id != item.listID else { return }
        await perform {
            switch await controller.move(item, to: list.id) {
            case let .moved(listTitle):
                confirm(NotesConfirmation(symbol: "arrow.turn.down.right", title: "Moved · \(listTitle)", subtitle: ""), closesPanel: false)
            case let .failed(reason):
                confirm(NotesConfirmation(symbol: "exclamationmark", title: reason, subtitle: ""), closesPanel: false)
            }
        }
    }

    /// Delete: the row waits crossed out like a tick, ⌘Z takes it back, then the reminder goes (row menu spec §6).
    func delete(_ item: ReminderItem) {
        guard allowsMenu(for: item) else { return }
        pendingDelete.append(item)
        pendingDeleteSince[item.id] = Date()
        let delay = doneUndoDelay
        pendingDeleteTasks[item.id] = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self?.commitDelete(item.id)
        }
    }

    func isPendingDelete(_ item: ReminderItem) -> Bool {
        pendingDelete.contains { $0.id == item.id }
    }

    /// When a waiting deletion was made; nil for any other item.
    func pendingDeleteStart(of item: ReminderItem) -> Date? {
        isPendingDelete(item) ? pendingDeleteSince[item.id] : nil
    }

    private func cancelPendingDelete(_ id: String) {
        pendingDeleteTasks.removeValue(forKey: id)?.cancel()
        pendingDeleteSince[id] = nil
        pendingDelete.removeAll { $0.id == id }
    }

    private func commitDelete(_ id: String) async {
        guard let index = pendingDelete.firstIndex(where: { $0.id == id }) else { return }
        let item = pendingDelete.remove(at: index)
        pendingDeleteTasks.removeValue(forKey: id)?.cancel()
        pendingDeleteSince[id] = nil
        if await !controller.delete(item) {
            let failure = NotesConfirmation(symbol: "exclamationmark", title: "Couldn't delete", subtitle: "")
            // Closing the panel commits waiting deletions: a failure then shows on the next opening.
            if isShown {
                confirm(failure, closesPanel: false)
            } else {
                noticeOnOpen = failure
            }
        }
        clampSelection()
    }

    /// "Give to agent" on a row.
    func handOff(_ item: ReminderItem) async {
        await perform {
            await start(item, savedNow: false)
        }
    }

    func detail(of item: ReminderItem) -> OpenItemDetail {
        let time = now()
        if let due = item.due {
            let state = NotesDateText.state(of: due, hasTime: item.hasDueTime, now: time, calendar: calendar)
            return .due(NotesDateText.summary(due, hasTime: item.hasDueTime, now: time, calendar: calendar), state: state)
        }
        if let handOff = controller.settings.handOff(of: item.id) {
            let agent: AgentKindChoice = handOff.label.hasPrefix("Codex") ? .codex : .claude
            return .handedOff(NotesDateText.handOff(label: handOff.label, at: handOff.at, now: time, calendar: calendar), agent: agent)
        }
        return .age(item.created.map { NotesDateText.age(since: $0, now: time) } ?? "")
    }

    /// The panel's clock, for "Agent ran yesterday".
    var currentDate: Date {
        now()
    }

    func list(withID id: String?) -> ReminderListInfo? {
        guard let id else { return nil }
        return controller.lists.first { $0.id == id }
    }

    // MARK: Summary and destination

    /// "Tomorrow, 16:00": when the note will remind, or nil without a date.
    var summaryDate: String? {
        parsedDate.map { NotesDateText.summary($0.date, hasTime: $0.hasTime, now: now(), calendar: calendar) }
    }

    /// The list the note goes to: the chip's, a list to create ("infra (new)"), or the default list.
    var summaryListTitle: String {
        if let project = draft.project {
            if let list = list(withID: project.listID) {
                return list.title
            }
            if let title = project.newListTitle {
                return "\(title) (new)"
            }
        }
        if let defaultList {
            return defaultList.title
        }
        // Reminders answered and has no list: the save will fail, say so before it.
        return controller.access == .granted && controller.hasLoadedLists ? Self.noListTitle : NotesController.unknownListTitle
    }

    static let noListTitle = "No list in Reminders"

    private var defaultList: ReminderListInfo? {
        controller.defaultList
    }

    /// Where ⌘↩ sends the typed note. A list still to create has nothing remembered: Claude Code on main, no folder.
    var draftDestination: AgentDestination {
        if let project = draft.project, project.listID == nil {
            return .standard
        }
        return controller.destination(for: draft.project?.listID)
    }

    // MARK: Saving

    private func saveTypedNote() async {
        guard hasText else { return }
        commitOpenList()
        switch await controller.save(draft) {
        case let .saved(item, listTitle):
            needsAccess = false
            resetDraft()
            confirm(NotesConfirmation(symbol: "checkmark", title: "Saved · \(listTitle)", subtitle: remindsText(item)), closesPanel: !returnsAfterSave, returnsToLine: returnsAfterSave)
        case .needsAccess:
            needsAccess = true
        case let .failed(reason):
            confirm(NotesConfirmation(symbol: "exclamationmark", title: "Couldn't save", subtitle: reason), closesPanel: false)
        }
    }

    /// Saves the typed note before a hand-off; nil when it was not saved (the panel says why).
    private func saveDraftForHandOff() async -> ReminderItem? {
        guard hasText else { return nil }
        commitOpenList()
        switch await controller.save(draft) {
        case let .saved(item, _):
            needsAccess = false
            resetDraft()
            return item
        case .needsAccess:
            needsAccess = true
            mode = .typing
            selectedRow = nil
            return nil
        case let .failed(reason):
            confirm(NotesConfirmation(symbol: "exclamationmark", title: "Couldn't save", subtitle: reason), closesPanel: false)
            return nil
        }
    }

    /// Before a ⌘↩ save (↩ takes the open list's row without saving): an exact match becomes the chip, and so does the
    /// "Create list" row (the list is created with the note). Text typed past the list keeps its `#…` as written.
    private func commitOpenList() {
        guard isListOpen else { return }
        if matches.isEmpty, let title = createListTitle {
            draft.apply(.createList(title))
        } else {
            draft.apply(.commitExact(lists: controller.lists))
        }
    }

    private func resetDraft() {
        cycleMatches = []
        // A line typed before an edit whose note was gone comes back after the saved line.
        draft = editKeptDraft ?? NoteDraft(text: "", project: nil)
        editKeptDraft = nil
        selectedRow = nil
    }

    private func remindsText(_ item: ReminderItem) -> String {
        guard let due = item.due else { return "No reminder" }
        return NotesDateText.reminds(due, hasTime: item.hasDueTime, now: now(), calendar: calendar)
    }

    /// Opens System Settings → Privacy & Security → Reminders.
    func openAccessSettings() {
        openURL(Self.remindersPrivacyURL)
    }

    // MARK: Handing off

    /// ⌘↩: the selected open item, else the typed note (saved first).
    private func handOffSelectionOrText() async {
        if let item = selectedItem {
            await start(item, savedNow: false)
            return
        }
        guard let item = await saveDraftForHandOff() else { return }
        await start(item, savedNow: true)
    }

    private func start(_ item: ReminderItem, savedNow: Bool) async {
        let agent = controller.destination(for: item.listID).agent
        switch await controller.handOff(item) {
        case let .started(label, listTitle):
            confirm(
                NotesConfirmation(symbol: "arrow.right", title: label, subtitle: "Started in Terminal · \(listTitle)", mark: agent),
                closesPanel: true
            )
        case let .needsFolder(listID, listTitle):
            showFolderPrompt(for: item, listID: listID, listTitle: listTitle, savedNow: savedNow)
        case let .failed(reason):
            let offersCopy = controller.failedCommand != nil
            confirm(
                NotesConfirmation(symbol: "exclamationmark", title: NotesController.terminalFailure, subtitle: offersCopy ? Self.copyCommandHint : reason),
                closesPanel: false, stays: offersCopy
            )
        case .ignored:
            break
        }
    }

    // MARK: Agent picker

    /// ⌘⇧↩ or a click on the destination line: for the selected open item, else the typed note.
    func openPicker() {
        guard mode == .typing, !isBusy else { return }
        let item = selectedItem
        guard item != nil || hasText else { return }
        pickerItem = item
        pickerAgents = controller.agents()
        pickerCurrent = item.map { controller.destination(for: $0.listID) } ?? draftDestination
        selectedRow = pickerAgents.firstIndex(where: isCurrentAgent) ?? 0
        mode = .picker
    }

    /// The checkmark: the same agent and instance (the rows carry no folder).
    func isCurrentAgent(_ destination: AgentDestination) -> Bool {
        guard destination.agent == pickerCurrent.agent else { return false }
        if destination.agent == .codex {
            return true
        }
        return (destination.instance ?? ClaudeInstance.mainName) == (pickerCurrent.instance ?? ClaudeInstance.mainName)
    }

    /// The folder the picker's note starts in, if one is remembered.
    var pickerFolder: String? {
        pickerCurrent.folder
    }

    /// Starts the agent and remembers it for the note's list. A typed note is saved first: its list may only exist then.
    func pickAgent(_ destination: AgentDestination) async {
        await perform {
            let item: ReminderItem
            let savedNow: Bool
            if let row = pickerItem {
                item = row
                savedNow = false
            } else {
                guard let saved = await saveDraftForHandOff() else { return }
                item = saved
                savedNow = true
            }
            pickerItem = nil
            controller.choose(destination, for: item.listID)
            await start(item, savedNow: savedNow)
        }
    }

    /// "Change Folder…" in the picker: the folder prompt for the note's list (a typed note is saved first).
    func changeFolder() async {
        await perform {
            let item: ReminderItem
            let savedNow: Bool
            if let row = pickerItem {
                item = row
                savedNow = false
            } else {
                guard let saved = await saveDraftForHandOff() else { return }
                item = saved
                savedNow = true
            }
            pickerItem = nil
            let title = list(withID: item.listID)?.title ?? NotesController.unknownListTitle
            showFolderPrompt(for: item, listID: item.listID, listTitle: title, savedNow: savedNow, isChange: true)
        }
    }

    // MARK: Folder prompt

    private func showFolderPrompt(for item: ReminderItem, listID: String, listTitle: String, savedNow: Bool, isChange: Bool = false) {
        folderItem = item
        folderNoteWasSaved = savedNow
        folderIsChange = isChange
        folderSuggestions = controller.folderSuggestions(for: listTitle)
        selectedRow = 0
        mode = .folder(listID: listID, listTitle: listTitle)
    }

    /// The folder prompt's question (spec §3.6); after "Change Folder…" the list may have one already.
    var folderPrompt: String? {
        guard case let .folder(_, listTitle) = mode else { return nil }
        return folderIsChange ? "Choose a folder for \(listTitle)" : "\(listTitle) has no folder yet. Where should the agent start?"
    }

    /// Remembers the folder for the list and starts the agent there.
    func pickFolder(_ path: String) async {
        await perform {
            guard let item = folderItem else { return }
            folderItem = nil
            controller.chooseFolder(path, for: item.listID)
            await start(item, savedNow: folderNoteWasSaved)
        }
    }

    /// "Choose Other Folder…": the standard folder chooser, then as a picked folder.
    func chooseOtherFolder() async {
        guard !isBusy, let choose = chooseFolderWithPanel, let path = await choose() else { return }
        await pickFolder(path)
    }

    // MARK: Confirmations

    private func confirm(_ confirmation: NotesConfirmation, closesPanel: Bool, stays: Bool = false, returnsToLine: Bool = false) {
        confirmationTask?.cancel()
        confirmationClosesPanel = closesPanel
        confirmationReturnsToLine = returnsToLine && !closesPanel
        confirmationStays = stays
        selectedRow = nil
        mode = .confirmation(confirmation)
        onConfirm?(closesPanel)
        guard !stays else { return }
        confirmationTask = Task { [weak self, confirmationDuration] in
            try? await Task.sleep(for: confirmationDuration)
            guard !Task.isCancelled else { return }
            self?.finishConfirmation()
        }
    }

    /// The confirmation goes away: after saving or starting the panel closes; after a failure it shows the note again.
    func finishConfirmation() {
        guard case .confirmation = mode else { return }
        confirmationTask?.cancel()
        confirmationTask = nil
        controller.failedCommand = nil
        confirmationStays = false
        confirmationReturnsToLine = false
        // The panel freezes what it shows when it starts closing (notes polish spec §5): ask while the confirmation
        // still shows, so it draws into the notch as it is.
        if confirmationClosesPanel {
            onClose?()
            // Closing: the confirmation stays until `closed()`.
            guard !isClosing else { return }
        }
        mode = .typing
        refreshDerived()
    }

    /// A key typed while a save's "Saved" leads back to the line: the confirmation ends and the text starts the next
    /// note, so the next one can be typed at once (polish batch spec §4.3). False when this confirmation ends otherwise.
    func typeDuringConfirmation(_ text: String) -> Bool {
        guard case .confirmation = mode, confirmationReturnsToLine, !text.isEmpty else { return false }
        finishConfirmation()
        textChanged(draft.text + text)
        return true
    }

    /// The demo's "Saved" (spec §9): shown as after a save, though nothing was saved; the demo closes the panel itself.
    func showDemoConfirmation(_ confirmation: NotesConfirmation) {
        resetDraft()
        confirmationTask?.cancel()
        confirmationTask = nil
        confirmationClosesPanel = true
        confirmationStays = true
        selectedRow = nil
        mode = .confirmation(confirmation)
    }

    /// The command Terminal could not run, offered for copying (spec §5.4).
    var failedCommand: String? {
        controller.failedCommand
    }

    func copyFailedCommand() {
        if let command = controller.failedCommand {
            copy(command)
        }
        finishConfirmation()
    }
}

/// Dates as the panel writes them, in English whatever the Mac's language (spec §3).
/// How urgent a due date is, which sets its color (date colors spec §1): a time already past, or a day already over,
/// is overdue; today is the rest of today (all day for a date without a time); soon is tomorrow and the day after;
/// later is further ahead.
nonisolated enum DueState: Equatable, Sendable {
    case overdue, today, soon, later
}

nonisolated enum NotesDateText {
    /// When a reminder with a date but no time rings: `EventKitRemindersStore.allDayAlarmHour`.
    static let allDayAlarmTime = "09:00"

    private static func formatter(_ format: String, _ calendar: Calendar) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = format
        return formatter
    }

    private static func dayOffset(of date: Date, from now: Date, calendar: Calendar) -> Int {
        calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
    }

    private static func time(_ date: Date, _ calendar: Calendar) -> String {
        formatter("HH:mm", calendar).string(from: date)
    }

    /// The state a due date is drawn in at `now`.
    static func state(of date: Date, hasTime: Bool, now: Date, calendar: Calendar) -> DueState {
        let offset = dayOffset(of: date, from: now, calendar: calendar)
        if offset < 0 || (hasTime && date < now) { return .overdue }
        switch offset {
        case 0: return .today
        case 1...2: return .soon
        default: return .later
        }
    }

    /// "Today", "Tomorrow", "Yesterday", "Fri" (this week ahead), "Nov 10", "Nov 10, 2027".
    static func day(_ date: Date, now: Date, calendar: Calendar) -> String {
        switch dayOffset(of: date, from: now, calendar: calendar) {
        case 0: return "Today"
        case 1: return "Tomorrow"
        case -1: return "Yesterday"
        case 2...6: return formatter("EEE", calendar).string(from: date)
        default:
            let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
            return formatter(sameYear ? "MMM d" : "MMM d, yyyy", calendar).string(from: date)
        }
    }

    /// "Tomorrow, 16:00"; a date without a time is the day alone.
    static func summary(_ date: Date, hasTime: Bool, now: Date, calendar: Calendar) -> String {
        let day = day(date, now: now, calendar: calendar)
        return hasTime ? "\(day), \(time(date, calendar))" : day
    }

    /// "Reminds tomorrow at 16:00", "Reminds on Friday at 11:00", "Reminds on Nov 10 at 09:00" (an all-day date
    /// reminds at 09:00).
    static func reminds(_ date: Date, hasTime: Bool, now: Date, calendar: Calendar) -> String {
        let at = hasTime ? time(date, calendar) : allDayAlarmTime
        let moment = hasTime ? date : calendar.date(bySettingHour: 9, minute: 0, second: 0, of: date) ?? date
        if moment < now {
            // An edited overdue note keeps its date: say it is past instead of "Reminds" (row menu review).
            let past: String
            switch dayOffset(of: date, from: now, calendar: calendar) {
            case 0: past = "today"
            case -1: past = "yesterday"
            default:
                let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
                past = formatter(sameYear ? "MMM d" : "MMM d, yyyy", calendar).string(from: date)
            }
            return "Overdue since \(past) at \(at)"
        }
        let day: String
        switch dayOffset(of: date, from: now, calendar: calendar) {
        case 0: day = "today"
        case 1: day = "tomorrow"
        case 2...6: day = "on " + formatter("EEEE", calendar).string(from: date)
        default:
            let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
            day = "on " + formatter(sameYear ? "MMM d" : "MMM d, yyyy", calendar).string(from: date)
        }
        return "Reminds \(day) at \(at)"
    }

    /// "3 d", "5 h", "now".
    static func age(since date: Date, now: Date) -> String {
        let seconds = max(0, now.timeIntervalSince(date))
        if seconds >= 86_400 {
            return "\(Int(seconds / 86_400)) d"
        }
        if seconds >= 3_600 {
            return "\(Int(seconds / 3_600)) h"
        }
        return "now"
    }

    /// "Claude · today 11:05" (the main instance goes unnamed, as in the panel's mockup), "Claude · work · Nov 4 09:30".
    static func handOff(label: String, at date: Date, now: Date, calendar: Calendar) -> String {
        let offset = dayOffset(of: date, from: now, calendar: calendar)
        let day = offset == 0 || abs(offset) == 1 ? day(date, now: now, calendar: calendar).lowercased() : day(date, now: now, calendar: calendar)
        let mainSuffix = " · \(ClaudeInstance.mainName)"
        let agent = label.hasSuffix(mainSuffix) ? String(label.dropLast(mainSuffix.count)) : label
        return "\(agent) · \(day) \(time(date, calendar))"
    }
}
