import SwiftUI

struct ClaudeSessionsSettingsSection: View {
    @Bindable var controller: ClaudeSessionsController
    @Bindable var settings: ClaudeCodeSettings
    let tmux: any WorkdeckTmuxing

    /// Read when the section is made, so the caption never flashes "Needs tmux", and again when it appears: tmux may
    /// have been installed since Settings last opened.
    @State private var tmuxAvailable: Bool

    init(controller: ClaudeSessionsController, settings: ClaudeCodeSettings, tmux: any WorkdeckTmuxing) {
        self.controller = controller
        self.settings = settings
        self.tmux = tmux
        _tmuxAvailable = State(initialValue: tmux.isAvailable)
    }

    var body: some View {
        Section {
            LabeledContent("Session hooks") {
                if controller.isHooksConnected {
                    Button("Disconnect…") { controller.reviewHooksDisconnect() }
                } else {
                    Button("Connect…") { controller.reviewHooksConnect() }
                        .disabled(!controller.canConnectHooks)
                }
            }
            .id(SettingsHooksReveal.row)
            if let review = controller.hooksReview {
                SettingsChangeReview(review: review, onCancel: controller.cancelHooksReview, onConfirm: controller.confirmHooksReview)
            }
            VStack(alignment: .leading, spacing: 4) {
                Toggle("Run Terminal chats in tmux", isOn: $settings.runsTerminalChatsInTmux)
                    .disabled(!TmuxSettingText.isEnabled(tmuxAvailable: tmuxAvailable))
                Text(TmuxSettingText.caption(tmuxAvailable: tmuxAvailable))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            SettingsHeader("Claude Code · Sessions", agent: .claudeCode)
        } footer: {
            Text(footer)
                .foregroundStyle(controller.hooksError == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.red))
        }
        .onAppear { tmuxAvailable = tmux.isAvailable }
    }

    private var footer: String {
        if let error = controller.hooksError {
            return error
        }
        if !controller.canConnectHooks {
            return "The session hook command is missing from the app bundle."
        }
        return "Adds hooks to ~/.claude/settings.json that tell Workdeck when sessions and agents start, stop and which tool they run. Prompts and answers are never stored; for tool calls only the tool name, a short target (file name, start of a command with secret-looking values masked, domain, search text) and, for file edits, how many lines were added and removed are kept."
    }
}

/// Scrolls Settings, one long form, to the session hooks once they are asked for from outside it: to their row, with the
/// review under it, or in the section's footer the reason there is none. Settings may be open already or open with it. What
/// Settings' own buttons open is in view.
struct SettingsHooksReveal: ViewModifier {
    static let row = "session hooks"

    let sessions: ClaudeSessionsController

    func body(content: Content) -> some View {
        ScrollViewReader { form in
            content.onChange(of: sessions.asksForHooksInSettings, initial: true) { _, isAsked in
                guard isAsked else { return }
                // A little under the top, so the section's header shows too.
                form.scrollTo(Self.row, anchor: UnitPoint(x: 0.5, y: 0.1))
                sessions.hooksShownInSettings()
            }
        }
    }
}
