import OSLog

/// Workdeck's unified log. Only sanitized values: never prompts, actions, descriptions, or tokens (spec §12.3).
nonisolated enum WorkdeckLog {
    static let subsystem = HelperConstants.appIdentifier
    static let sessions = Logger(subsystem: subsystem, category: "sessions")
    static let alerts = Logger(subsystem: subsystem, category: "alerts")
    static let keepAwake = Logger(subsystem: subsystem, category: "keepAwake")
    static let limits = Logger(subsystem: subsystem, category: "limits")
    /// Codex's limits from session files and app-server (diagnosing figures that stop updating).
    static let codexLimits = Logger(subsystem: subsystem, category: "codexLimits")
    static let chats = Logger(subsystem: subsystem, category: "chats")
    static let updates = Logger(subsystem: subsystem, category: "updates")
    /// Quick notes: counts and errors only, never a note's text or title.
    static let notes = Logger(subsystem: subsystem, category: "notes")
    /// App launch: the detected launch kind only.
    static let app = Logger(subsystem: subsystem, category: "app")
    /// The `workdeck` command's socket into the app: request names and refusals only.
    static let cli = Logger(subsystem: subsystem, category: "cli")
    /// Control Room's writing to chats: the action, counts and reasons only, never text, screens, titles or names.
    static let controlRoom = Logger(subsystem: subsystem, category: "controlRoom")
    /// Other Macs: states, versions and counts only, never a Mac's name, user or address.
    static let macs = Logger(subsystem: subsystem, category: "macs")
}
