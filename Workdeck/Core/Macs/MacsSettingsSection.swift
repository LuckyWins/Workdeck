import AppKit
import SwiftUI

/// Settings → Macs (other Macs spec §10, artboard 0B′): the Macs seen from here, then those that see this one and what lets
/// another in.
struct MacsSettingsSection: View {
    static let sharing = URL(string: "x-apple.systempreferences:com.apple.Sharing-Settings.extension")!
    private static let refreshInterval: Duration = .seconds(10)

    let macs: MacsController
    let visitors: VisitorsController
    let settings: AppSettings
    /// Control Room's cards.
    let openAddMac: () -> Void
    let openRemoveMac: (MacID) -> Void
    var pasteboard = NSPasteboard.general
    var clock: any Clock<Duration> = ContinuousClock()

    @Environment(\.openURL) private var openURL
    @State private var removing: VisitorsController.Visitor?
    @State private var removeError: String?
    @State private var isInviting = false
    @State private var inviteFailed = false

    /// A Mac sees this one, or is invited to.
    private var isUsed: Bool { !visitors.visitors.isEmpty || visitors.invitation != nil }

    /// Each box is one row of the form, as a form draws a line under every row and 0B′ has none under a box's title.
    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 12) {
                caption("Macs you see")
                    .id(SettingsReveal.macs)
                ForEach(macs.macs) { mac in
                    SeenMacRow(mac: mac, rename: { macs.rename(mac.id, to: $0) }, remove: { openRemoveMac(mac.id) })
                    Divider()
                }
                Button("Add a Mac…", action: openAddMac)
            }
            .padding(.vertical, 4)
            // Each look at Remote Login runs a program: again and again only with something to keep up to date.
            .task(id: isUsed) {
                await visitors.refresh()
                while isUsed, (try? await clock.sleep(for: Self.refreshInterval)) != nil { await visitors.refresh() }
            }
            // Back from System Settings.
            .background { WindowKeyWatch { Task { await visitors.refresh() } } }
        } header: {
            SettingsHeader("Macs", symbol: "macmini.fill", color: .indigo)
        }
        Section {
            VStack(alignment: .leading, spacing: 12) {
                caption("Macs that see this one")
                ForEach(visitors.visitors) { visitor in
                    row(visitor)
                    Divider()
                }
                if let removeError { failure(removeError) }
                if visitors.isRemoteLoginOn == false {
                    line(Text("Other Macs connect through Remote Login. Turn it on first.").font(.system(size: 12.5))
                        .foregroundStyle(Color(nsColor: ControlRoomChoiceMetrics.warning))) {
                        Button("Open Sharing…") { openURL(Self.sharing) }
                    }
                } else {
                    line(Text("Let another Mac see this one's chats and work in them.").font(.system(size: 12)).foregroundStyle(.secondary)) {
                        Button("Invite Another Mac…", action: invite).disabled(isInviting)
                    }
                    if inviteFailed { failure("An invitation could not be made. Try again.") }
                }
                if let invitation = visitors.invitation {
                    InvitationBox(invitation: invitation, isCopied: visitors.isInvitationCopied, copy: { copy(invitation) }, cancel: visitors.cancelInvitation)
                }
            }
            .padding(.vertical, 4)
            .onChange(of: visitors.visitors.map(\.id)) { removeError = nil }
        } footer: {
            if Self.mentionsLaunchAtLogin(visitors, settings) {
                Text("After a restart this Mac is offline for them until Workdeck is opened. Turn on Launch at login.")
                    .foregroundStyle(.secondary)
            }
        }
        .alert(
            MacsText.removeVisitorTitle(removing?.name ?? ""),
            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing
        ) { visitor in
            Button("Remove", role: .destructive) { removeError = Self.remove(visitor, from: visitors) }
            Button("Cancel", role: .cancel) {}
        } message: { visitor in
            Text(MacsText.removeVisitorMessage(visitor.name))
        }
    }

    /// Only while a Mac would miss this one.
    static func mentionsLaunchAtLogin(_ visitors: VisitorsController, _ settings: AppSettings) -> Bool {
        !visitors.visitors.isEmpty && !settings.launchAtLogin
    }

    /// Returns what to say when its line could not be taken out: it still sees this Mac then.
    static func remove(_ visitor: VisitorsController.Visitor, from visitors: VisitorsController) -> String? {
        visitors.remove(visitor.id) ? nil : "\(visitor.name) could not be removed. Try again."
    }

    private func caption(_ title: String) -> some View {
        Text(title)
            .textCase(.uppercase)
            .font(.system(size: 11, weight: .semibold))
            .tracking(0.66)
            .foregroundStyle(.secondary)
            .accessibilityLabel(title)
            .accessibilityAddTraits(.isHeader)
    }

    private func failure(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.red)
    }

    private func row(_ visitor: VisitorsController.Visitor) -> some View {
        let said = MacsText.visitor(isConnected: visitor.connectedSince != nil, lastSeen: visitor.lastSeen, now: Date())
        return line(MacLines(name: visitor.name, lines: [said])) {
            Button("Remove…") { removing = visitor }
        }
    }

    private func line(_ text: some View, @ViewBuilder buttons: () -> some View) -> some View {
        HStack(spacing: 10) {
            text.frame(maxWidth: .infinity, alignment: .leading)
            buttons()
        }
    }

    private func invite() {
        isInviting = true
        inviteFailed = false
        Task {
            switch await visitors.invite() {
            case let .success(invitation): copy(invitation)
            // The row says it from now on.
            case .failure(.remoteLoginOff): break
            case .failure: inviteFailed = true
            }
            isInviting = false
        }
    }

    private func copy(_ invitation: OpenInvitation) {
        // It may be over by now.
        guard visitors.invitation == invitation else { return }
        CopiedInvitation(invitation, of: visitors, to: pasteboard)
        visitors.isInvitationCopied = true
    }
}

/// Tells when the window it is in becomes the one in use.
private struct WindowKeyWatch: NSViewRepresentable {
    let onKey: () -> Void

    func makeNSView(context: Context) -> Watch { Watch() }

    func updateNSView(_ view: Watch, context: Context) { view.onKey = onKey }

    final class Watch: NSView {
        var onKey: (() -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            guard let window else { return }
            NotificationCenter.default.addObserver(self, selector: #selector(becameKey), name: NSWindow.didBecomeKeyNotification, object: window)
        }

        @objc private func becameKey() { onKey?() }
    }
}

/// An invitation on the pasteboard. Whoever has its text can connect, so it is marked as a secret for clipboard managers and
/// taken off once the invitation is over, unless something else was copied since.
final class CopiedInvitation {
    static let secret = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")

    private let pasteboard: NSPasteboard
    private let change: Int

    @discardableResult
    init(_ invitation: OpenInvitation, of visitors: VisitorsController, to pasteboard: NSPasteboard) {
        let item = NSPasteboardItem()
        item.setString(invitation.text, forType: .string)
        item.setString("", forType: Self.secret)
        pasteboard.clearContents()
        pasteboard.writeObjects([item])
        self.pasteboard = pasteboard
        change = pasteboard.changeCount
        // Its next change is this one's end, on the main actor as the controller is; as Workdeck quits, nothing later runs.
        withObservationTracking { _ = visitors.invitation } onChange: { MainActor.assumeIsolated { self.takeOff() } }
    }

    private func takeOff() {
        if pasteboard.changeCount == change { pasteboard.clearContents() }
    }
}

/// A Mac's name and what is said of it.
private struct MacLines: View {
    let name: String
    let lines: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(name).fontWeight(.bold)
            ForEach(lines, id: \.self) { line in
                Text(line).font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
        }
    }
}

/// A Mac seen from here, by its own name. Its short one is changed in the row: Return and leaving the field keep it, Esc does not.
private struct SeenMacRow: View {
    let mac: SeenMac
    let rename: (String) -> Void
    let remove: () -> Void

    /// `nil` while the field has the name as it is.
    @State private var typed: String?
    /// Esc, until the field has the keyboard again.
    @State private var isCancelled = false
    @FocusState private var isTyping: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                MacLines(name: mac.fullName, lines: [MacsText.state(mac.status, now: Date()), "Workdeck \(mac.version)"])
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("Remove…", action: remove)
            }
            HStack {
                Text(verbatim: ControlRoomText.renameMacField)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                TextField(ControlRoomText.renameMacField, text: text, prompt: Text(verbatim: MacShortName.suggested(mac.fullName)))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 130)
                    .focused($isTyping)
                    .onSubmit(save)
                    .onExitCommand(perform: cancel)
                    .help(ControlRoomText.renameMacNote)
            }
        }
        .onChange(of: isTyping) { if isTyping { isCancelled = false } else { save() } }
        // The window closes with the keyboard in the field.
        .onDisappear(perform: save)
    }

    /// The field writes its text once more as it is left: that is nothing typed.
    private var text: Binding<String> {
        Binding(get: { typed ?? mac.name }, set: { if !isCancelled, $0 != typed ?? mac.name { typed = $0 } })
    }

    /// The field shows the name as it is only once it is left.
    private func cancel() {
        (typed, isCancelled, isTyping) = (nil, true, false)
    }

    private func save() {
        // Unchanged it may have the number that tells it from another of its name.
        if let typed, typed != mac.name { rename(typed) }
        typed = nil
    }
}

/// The open invitation (0B′).
private struct InvitationBox: View {
    let invitation: OpenInvitation
    /// Not one that the command made.
    let isCopied: Bool
    let copy: () -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(isCopied ? "Invitation copied" : "Open invitation").fontWeight(.bold)
                Spacer()
                // On its own seconds.
                TimelineView(.periodic(from: invitation.until - VisitorsController.invitationLimit, by: 1)) { context in
                    Text(MacsText.timeLeft(until: invitation.until, now: context.date))
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(Color(nsColor: ControlRoomPickerMetrics.title))
                }
            }
            Text(invitation.text)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(Color(nsColor: ControlRoomPickerMetrics.title))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 9)
                .padding(.vertical, 7)
                .background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: 7))
                .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(Color(nsColor: .separatorColor)) }
                // A secret is not read aloud; the button has it.
                .accessibilityHidden(true)
            Text("On the other Mac, open Control Room, choose Add a Mac and paste it. It works once. Until then whoever has this line can connect, so send it only to yourself.")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(isCopied ? "Copy Again" : "Copy", action: copy)
                Button("Cancel Invitation", action: cancel)
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 12)
        .background(Color(nsColor: .quaternarySystemFill), in: .rect(cornerRadius: 10))
    }
}
