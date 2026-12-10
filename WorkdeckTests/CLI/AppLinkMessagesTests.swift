import Foundation
import Testing
@testable import Workdeck

struct AppLinkMessagesTests {
    @Test func requestRawValues() {
        #expect(AppLinkRequest.allCases.map(\.rawValue) == ["lid-status", "lid-on", "lid-off", "start-tmux"])
    }

    @Test func lidReportRoundTrips() throws {
        let report = LidReport(isActive: true, isWanted: true, needsApproval: false, unavailable: nil, onBattery: true,
                               batteryPercent: 42, threshold: 20, thermal: "fair", notice: "Cut off")
        let response = AppLinkResponse(error: nil, lid: report)
        let decoded = try JSONDecoder().decode(AppLinkResponse.self, from: JSONEncoder().encode(response))
        #expect(decoded == response)
    }

    @Test func socketLivesInTheSupportFolder() {
        let url = AppLink.socketURL(supportDirectory: WorkdeckPaths.standard().supportDirectory)
        #expect(url.path.hasSuffix("Workdeck/cli.sock"))
    }
}
