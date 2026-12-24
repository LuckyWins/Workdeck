import Foundation

/// The pane picker's sections (control room part 2 spec §7), in the order the picker lists them. `past` has the chats that
/// ended (`PastChats`), the others those in Workdeck's tmux.
nonisolated enum ControlRoomPickerSection: CaseIterable, Sendable {
    case waitingOffScreen, offScreen, past, onScreen

    var title: String {
        switch self {
        case .waitingOffScreen: ControlRoomText.pickerWaitingOffScreen
        case .offScreen: ControlRoomText.pickerOffScreen
        case .past: ControlRoomText.pickerPast
        case .onScreen: ControlRoomText.pickerOnScreen
        }
    }
}

/// What a picker row says about its chat.
nonisolated enum ControlRoomPickerState: Equatable, Sendable {
    case asksQuestion(since: Date), needsYou(since: Date), working, stopped(ControlRoomChatState.Stop), finished, idle(since: Date)

    /// How long an idle chat still counts as finished.
    static let finishedWindow: TimeInterval = 10 * 60

    func text(now: Date, calendar: Calendar = .current) -> String {
        switch self {
        case .asksQuestion(let since):
            "asks a question · \(ControlRoomText.relativeTime(since, now: now, calendar: calendar))"
        case .needsYou(let since):
            "needs you · \(ControlRoomText.relativeTime(since, now: now, calendar: calendar))"
        case .working:
            "working"
        case .stopped(let stop):
            ControlRoomChatState.stopped(stop).word
        case .finished:
            "✓ finished"
        case .idle(let since):
            Self.idleText(since: since, now: now)
        }
    }

    var isOrange: Bool {
        switch self {
        case .asksQuestion, .needsYou, .stopped(.atLimit): true
        case .working, .stopped(.afterLimit), .finished, .idle: false
        }
    }

    private static func idleText(since: Date, now: Date) -> String {
        let minutes = max(0, Int(now.timeIntervalSince(since) / 60))
        if minutes < 60 { return "idle \(minutes) min" }
        if minutes < 24 * 60 { return "idle \(minutes / 60) h" }
        return "idle \(minutes / (24 * 60)) d"
    }
}

/// One chat in the picker. `title` is display-only; the descriptions and the mirror leave it out.
nonisolated struct ControlRoomPickerRow: Identifiable, Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    /// The tmux session's name.
    let id: String
    let project: String
    let title: String
    let state: ControlRoomPickerState
    /// The pane it is in, when on screen.
    let slot: Int?
    /// The other Mac it is on.
    var mac: MacNames?

    var description: String { "ControlRoomPickerRow(\(id))" }

    var customMirror: Mirror {
        Mirror(self, children: ["id": id, "project": project, "state": state, "slot": slot as Any], displayStyle: .struct)
    }
}

nonisolated enum ControlRoomPicker {
    /// The chats in Workdeck's tmux in the picker's sections, empty ones left out, each by last activity, newest first.
    /// `call` gives the call a chat's session ID waits on, `mac` the names of the other Mac a tmux session is on.
    static func sections(
        chats: [String: ControlRoomTmuxChat],
        grid: ControlRoomGrid,
        query: String,
        call: (String) -> PendingCall?,
        mac: (String) -> MacNames? = { _ in nil },
        now: Date
    ) -> [(ControlRoomPickerSection, [ControlRoomPickerRow])] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var grouped: [ControlRoomPickerSection: [(Date, String, ControlRoomPickerRow)]] = [:]
        for (name, chat) in chats where !chat.isForItsPaneOnly || grid.slot(of: name) != nil {
            let row = ControlRoomPickerRow(
                id: name,
                project: chat.chat.project,
                title: chat.isBlank ? ControlRoomText.pickerNewChat : (chat.title ?? ControlRoomText.pickerNewChat),
                state: state(of: chat, call: call, now: now),
                slot: grid.slot(of: name),
                mac: mac(name)
            )
            if !needle.isEmpty,
               !row.project.localizedCaseInsensitiveContains(needle),
               !row.title.localizedCaseInsensitiveContains(needle),
               !(row.mac.map { [$0.name, $0.fullName].contains { $0.localizedCaseInsensitiveContains(needle) } } ?? false) { continue }
            let section: ControlRoomPickerSection = row.slot != nil ? .onScreen
                : chat.status == .waiting ? .waitingOffScreen : .offScreen
            grouped[section, default: []].append((chat.lastActivity, name, row))
        }
        return ControlRoomPickerSection.allCases.compactMap { section in
            guard let entries = grouped[section], !entries.isEmpty else { return nil }
            let sorted = entries.sorted { ($0.0, $1.1) > ($1.0, $0.1) }
            return (section, sorted.map(\.2))
        }
    }

    private static func state(of chat: ControlRoomTmuxChat, call: (String) -> PendingCall?, now: Date) -> ControlRoomPickerState {
        switch chat.state {
        case .live(.waiting):
            if case .questions = call(chat.chat.sessionID) { return .asksQuestion(since: chat.since) }
            return .needsYou(since: chat.since)
        case .live(.working), .live(.compacting):
            return .working
        case .stopped(let stop):
            return .stopped(stop)
        case .live(.idle), .ended:
            if now.timeIntervalSince(chat.lastActivity) <= ControlRoomPickerState.finishedWindow { return .finished }
            return .idle(since: chat.lastActivity)
        }
    }
}
