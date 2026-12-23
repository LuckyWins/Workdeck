import Foundation
@testable import Workdeck

/// Records what the handler asks about other Macs and answers what the test sets.
@MainActor
final class FakeMacsControl: MacsControlling {
    enum Call: Equatable {
        case invite, cancel, look, add(String, String?, String?), tryNow(MacID), removeSeen(MacID), removeVisitor(MacID)
    }

    static let sample = MacsReport(
        visitors: [MacsReport.Row(id: MacsReport.Row.id(ofVisitor: .mini), name: "MacBook Pro", state: "connected", isConnected: true, since: fixedNow)],
        macs: [MacsReport.Row(id: MacsReport.Row.id(ofSeen: .studio), name: "Office mini", state: "offline", isConnected: false,
                              since: fixedNow.addingTimeInterval(6 * 3600 + 4 * 60))],
        invitation: nil, isRemoteLoginOn: true, candidates: [])

    private(set) var calls: [Call] = []
    var current = FakeMacsControl.sample
    var inviteResult: Result<String?, MacsRefusal> = .success(nil)
    var addResult: Result<String?, MacsRefusal> = .success("Added Studio.")
    var removeResult: Result<String?, MacsRefusal> = .success(nil)
    /// Adding goes on until its command is gone.
    var addsForever = false
    var addingTakes = Duration.zero
    private(set) var wasCancelled = false

    func report() async -> MacsReport { current }

    func invite() async -> Result<String?, MacsRefusal> {
        calls.append(.invite)
        return inviteResult
    }

    func cancelInvitation() { calls.append(.cancel) }
    func look() { calls.append(.look) }

    func add(_ target: String, user: String?, password: String?) async -> Result<String?, MacsRefusal> {
        calls.append(.add(target, user, password))
        try? await Task.sleep(for: addingTakes)
        if Task.isCancelled { wasCancelled = true }
        if addsForever {
            while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
            wasCancelled = true
        }
        return addResult
    }

    func tryNow(_ id: MacID) { calls.append(.tryNow(id)) }

    func remove(seen id: MacID) async -> Result<String?, MacsRefusal> {
        calls.append(.removeSeen(id))
        return removeResult
    }

    func remove(visitor id: MacID) -> Result<String?, MacsRefusal> {
        calls.append(.removeVisitor(id))
        return removeResult
    }
}
