import Foundation

/// A fresh, empty `UserDefaults` for one test. Its suite is a path in a temporary folder, so CFPreferences keeps the
/// plist there instead of in `~/Library/Preferences`, where every named test suite used to leave a file for good.
func makeTestDefaults() -> UserDefaults {
    UserDefaults(suiteName: makeTemporaryDirectory().appending(path: "defaults").path)!
}

/// An empty folder that stands for the home folder where a controller reads chat titles: tests never read the real one.
let testTitleHome: URL = {
    let url = FileManager.default.temporaryDirectory.appending(path: "workdeck-test-title-home-\(UUID().uuidString)", directoryHint: .isDirectory)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}()
