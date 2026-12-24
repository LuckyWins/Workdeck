import Foundation

/// Why a connected Mac shows no chats, or opens none here (other Macs clarity spec §3): the line under its heading. What to do
/// about it is done on that Mac: Workdeck changes nothing there.
nonisolated enum ControlRoomMacNote: Equatable {
    case hooksOff, noTmux

    var text: String {
        switch self {
        case .hooksOff: ControlRoomText.macHooksOff
        case .noTmux: ControlRoomText.macNoTmux
        }
    }

    /// What to do about it on `mac`, a step a line.
    func steps(on mac: String) -> [AttributedString] {
        switch self {
        case .hooksOff: [AttributedString(ControlRoomText.macConnectClaude(on: mac)), AttributedString(ControlRoomText.macConnectCodex(on: mac))]
        case .noTmux: [ControlRoomText.macInstallTmux(on: mac)]
        }
    }

    /// `nil` when nothing is missing, and without a state: the Mac's heading says then that it is away. Without hooks there is
    /// no chat to open, so that goes first.
    static func of(_ state: MacState?) -> ControlRoomMacNote? {
        guard let state else { return nil }
        if !state.hasClaudeHooks, !state.hasCodexHooks { return .hooksOff }
        return state.hasTmux ? nil : .noTmux
    }
}

/// What the card of How to… says: what is off on a Mac, by the short name it had as the card opened.
nonisolated struct ControlRoomMacHelp: Equatable, DescribedByType {
    let name: String
    let note: ControlRoomMacNote

    var type: String { "ControlRoomMacHelp" }

    var steps: [AttributedString] { note.steps(on: name) }
}
