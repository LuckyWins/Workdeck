import Foundation
import Testing
@testable import Workdeck

struct AccountPickerScreenTests {
    private typealias F = InteractiveFixtures

    private let apiServer = "-Users-test-Projects-api-server"

    private func lines(defaultAccounts: [String: String]) -> [String] {
        var data = F.data(chats: F.chats)
        data.defaultAccounts = defaultAccounts
        var state = F.state(data)
        InteractiveModel.push(.accountPicker(AccountPicker(purpose: .defaultAccount(apiServer), choices: ["None", "main", "work"])), &state)
        return InteractiveModel.lines(state, width: 80, height: 30, now: fixedNow).map(\.plainText)
    }

    @Test func thePickerListsNoneFirstAndMarksTheCurrent() {
        let marked = lines(defaultAccounts: [apiServer: "work"])
        #expect(marked.contains { $0.contains("Default account for api-server?") })
        let rows = marked.filter { $0.contains("1. ") || $0.contains("2. ") || $0.contains("3. ") }
        #expect(rows.count == 3)
        #expect(rows[0].contains("None") && !rows[0].contains("current"))
        #expect(rows[1].contains("main") && !rows[1].contains("current"))
        #expect(rows[2].contains("work") && rows[2].contains("current"))

        // Without a default (or one naming a gone account) None is the current one.
        let none = lines(defaultAccounts: [:]).filter { $0.contains("1. ") }
        #expect(none.count == 1 && none[0].contains("None") && none[0].contains("current"))
        #expect(lines(defaultAccounts: [apiServer: "gone"]).contains { $0.contains("None") && $0.contains("current") })
    }
}
