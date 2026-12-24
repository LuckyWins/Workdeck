import Foundation

/// The name and password asked for in Add a Mac's box. `target` may be an invitation, so the descriptions name nothing.
nonisolated struct MacSignIn: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    var target: String
    /// The Mac's, for the box's title.
    var name: String
    var user: String
    var password = ""
    /// The Mac did not take this password. It shows as dots, so what is typed next replaces it.
    var isRefused = false
    var isOnPassword: Bool

    init(target: String, name: String, user: String) {
        self.target = target
        self.name = name
        self.user = user
        isOnPassword = !user.isEmpty
    }

    var description: String { "MacSignIn" }
    var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
}

/// What is typed on `/macs`, gone when it closes. An invitation and a password are among it, so the descriptions name nothing.
nonisolated struct MacsEntry: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    /// An invitation, or `user@host`.
    var line = ""
    var signIn: MacSignIn?
    /// ⏎ put the open invitation away; it stays good.
    var hidesInvitation = false

    var description: String { "MacsEntry" }
    var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
}

/// `/macs`: the lists, Add a Mac, a Mac's box and Remove's question (other Macs spec §5).
extension InteractiveModel {
    nonisolated static func handleMacs(_ key: TerminalKey, _ state: inout InteractiveState) -> [InteractiveEffect] {
        if MacsScreen.shownInvitation(state) != nil {
            switch key {
            case .enter: state.macs.hidesInvitation = true
            case .character("x"): return [.cancelMacInvitation]
            case .up, .down: break
            default: return handleOther(key, &state)
            }
            return []
        }
        guard key == .enter else { return handleOther(key, &state) }
        switch selectedKey(state) {
        case MacsScreen.inviteKey:
            state.macs.hidesInvitation = false
            // The one that is open may be on its way to the other Mac: a new one would end it.
            return MacsScreen.shownInvitation(state) == nil ? [.inviteMac] : []
        case MacsScreen.addKey:
            push(.addMac, &state)
            return [.loadMacs]
        case let id?:
            if let row = MacsScreen.rows(state).first(where: { $0.id == id }) { push(.macActions(row), &state) }
        case nil: break
        }
        return []
    }

    nonisolated static func handleAddMac(_ key: TerminalKey, _ state: inout InteractiveState) -> [InteractiveEffect] {
        if let signIn = state.macs.signIn { return handleSignIn(key, signIn, &state) }
        let candidates = state.data.macs?.report?.candidates ?? []
        switch key {
        case .up: move(-1, &state)
        case .down: move(1, &state)
        case .escape:
            if state.macs.line.isEmpty { pop(&state) } else { state.macs.line = "" }
        case .backspace: _ = state.macs.line.popLast()
        // An invitation's, from its line breaks; before a name's end it is told.
        case .character(" ") where state.macs.line.isEmpty || MacLine.isInvitation(state.macs.line): break
        case .character(let character):
            state.macs.line.append(character)
            state.selection = candidates.count
        case .enter:
            if candidates.indices.contains(state.selection) {
                let mac = candidates[state.selection]
                return [.addMac(MacToAdd(target: mac.id, name: mac.name))]
            }
            let line = state.macs.line
            switch MacLine(line) {
            case .invitation(let invitation): return [.addMac(MacToAdd(target: line, name: CLIText.sanitized(invitation.name)))]
            case .unusable(let text): state.message = MacsScreen.message(text, .error, width: state.viewWidth)
            case .address(let user, let address): return [.addMac(MacToAdd(target: line.filter { !$0.isWhitespace }, name: address.host, user: user))]
            case .other: if !line.isEmpty { state.message = StyledLine(CLIMacs.notAnAddress, .error) }
            }
        default: break
        }
        return []
    }

    private nonisolated static func handleSignIn(_ key: TerminalKey, _ shown: MacSignIn, _ state: inout InteractiveState) -> [InteractiveEffect] {
        var signIn = shown
        switch key {
        case .escape:
            state.macs.signIn = nil
            return []
        case .up, .down, .tab, .shiftTab: signIn.isOnPassword.toggle()
        case .backspace where signIn.isOnPassword:
            signIn.password = signIn.isRefused ? "" : String(signIn.password.dropLast())
            signIn.isRefused = false
        case .backspace: _ = signIn.user.popLast()
        case .character(let character) where signIn.isOnPassword:
            signIn.password = (signIn.isRefused ? "" : signIn.password) + String(character)
            signIn.isRefused = false
        case .character(let character): signIn.user.append(character)
        case .enter:
            let user = signIn.user.trimmingCharacters(in: .whitespaces)
            let problem = MacsText.userProblem(user)
            guard !user.isEmpty, problem == nil else {
                signIn.isOnPassword = false
                if let problem { state.message = MacsScreen.message(problem, .error, width: state.viewWidth) }
                break
            }
            guard signIn.isOnPassword, !signIn.password.isEmpty else { signIn.isOnPassword = true; break }
            let mac = MacToAdd(target: signIn.target, name: signIn.name, user: user, password: signIn.password)
            // From here on only the effect has it, which gives it back when the Mac does not take it.
            signIn.password = ""
            state.macs.signIn = signIn
            return [.addMac(mac)]
        default: break
        }
        state.macs.signIn = signIn
        return []
    }

    nonisolated static func handleMacActions(_ key: TerminalKey, _ row: MacsReport.Row, _ state: inout InteractiveState) -> [InteractiveEffect] {
        let choices = MacsScreen.actions(row)
        return handleChoice(key, count: choices.count, &state) { index, state in
            switch choices[index] {
            case MacsScreen.tryNow: return [.tryMac(row.id)]
            case MacsScreen.remove: push(.confirmRemoveMac(row), &state)
            default: break
            }
            return []
        }
    }
}

extension EffectRunner {
    /// The list for `/macs`; `starting` runs just before the app is started, which only the first ask may do. While a Mac is
    /// being added those on the network are looked for too.
    func macsLoad(isLooking: Bool, starting: (@Sendable () -> Void)?) async -> MacsLoad {
        if let starting, case .failure(let error) = await appLink.ensureAppOffMainActor(starting: starting) { return .unreachable(error.message) }
        return switch await appLink.macs(isLooking ? .macLook : .macs) {
        case .success(let answer): .report(answer.report)
        case .failure(let error): .unreachable(error.message)
        }
    }

    /// Does what `/macs` asks of the app. A failure's text is the message, and the list is read again.
    func performMacs(_ request: AppLinkRequest, _ mac: MacCall? = nil, state: inout InteractiveState) async {
        await finishMacs(await appLink.macs(request, mac), state: &state)
    }

    func addMac(_ mac: MacToAdd, state: inout InteractiveState) async {
        let answer = await appLink.addMac(mac)
        if answer == .failure(.failed(AppLink.needsPassword)) {
            state.message = nil
            state.macs.signIn = MacSignIn(target: mac.target, name: mac.name, user: mac.user ?? "")
            return
        }
        if case .success = answer {
            state.macs = MacsEntry(hidesInvitation: state.macs.hidesInvitation)
            if state.screen == .addMac { InteractiveModel.pop(&state) }
        } else if case .failure(let error) = answer, let password = mac.password {
            state.macs.signIn?.password = password
            state.macs.signIn?.isRefused = if case .passwordRefused = error { true } else { false }
        }
        await finishMacs(answer, state: &state)
    }

    /// The question before said what stays there, unless the Mac was connected as it was asked and did not confirm.
    func removeMac(_ id: String, wasConnected: Bool, state: inout InteractiveState) async {
        let answer = await appLink.macs(.macRemove, MacCall(id: id))
        await finishMacs(answer.map { MacsAnswer(report: $0.report, note: wasConnected ? $0.note : nil) }, state: &state)
    }

    private func finishMacs(_ answer: Result<MacsAnswer, AppLinkError>, state: inout InteractiveState) async {
        // The notice drawn while it waited goes.
        state.message = nil
        var data = state.data
        switch answer {
        case .success(let answer):
            data.macs = .report(answer.report)
            state.message = answer.note.map { MacsScreen.message($0, .plain, width: state.viewWidth) }
        case .failure(let error):
            state.message = MacsScreen.message(error.message, .error, width: state.viewWidth)
            data.macs = await macsLoad(isLooking: state.screen == .addMac, starting: nil)
        }
        InteractiveModel.replaceData(data, &state)
    }
}
