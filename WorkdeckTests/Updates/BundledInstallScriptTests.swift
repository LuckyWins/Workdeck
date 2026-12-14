import Foundation
import Testing
@testable import Workdeck

/// `workdeck update` runs the copy of the site's `install.sh` inside the app (settings spec §7).
struct BundledInstallScriptTests {
    @Test func theBundledScriptIsTheSitesScript() throws {
        let bundled = try #require(Bundle.main.url(forResource: "install", withExtension: "sh"))
        let site = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "site/install.sh")
        #expect(try Data(contentsOf: bundled) == Data(contentsOf: site))
        #expect(bundled.path.hasSuffix("Workdeck.app/Contents/Resources/install.sh"))
    }
}
