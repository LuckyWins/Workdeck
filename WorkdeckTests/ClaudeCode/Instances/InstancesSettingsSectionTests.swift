import Foundation
import Testing
@testable import Workdeck

@MainActor
struct InstancesSettingsSectionTests {
    let home = makeTemporaryDirectory()
    let defaults = makeTestDefaults()

    private func makeController(extra: [String] = ["work"]) async throws -> ClaudeInstancesController {
        let controller = ClaudeInstancesController(
            store: ClaudeInstanceStore(defaults: defaults, home: home),
            aliasFile: ShellAliasFile(url: home.appending(path: ".zshrc")),
            launcher: FakeTerminalLauncher()
        )
        for name in extra {
            _ = controller.addWithoutSignIn(named: name)
        }
        return controller
    }

    private func instance(_ name: String, in controller: ClaudeInstancesController) throws -> ClaudeInstance {
        try #require(controller.instances.first { $0.name == name })
    }

    @Test func eachAccountHasASwitch() async throws {
        let controller = try await makeController()
        for instance in controller.instances {
            let state = InstancesSettingsSection.rowState(for: instance, in: controller)
            #expect(state.switchLabel == "\(instance.name) on")
            #expect(state.isOn)
            #expect(state.isSwitchEnabled)
            #expect(state.offCaption == nil)
            #expect(!state.isDimmed)
        }
    }

    @Test func anAccountOffSaysOff() async throws {
        let controller = try await makeController()
        let work = try instance("work", in: controller)
        #expect(InstancesSettingsSection.setOn(false, for: work, in: controller) == nil)
        let state = InstancesSettingsSection.rowState(for: work, in: controller)
        #expect(!state.isOn)
        #expect(state.offCaption == "Off")
        #expect(state.isDimmed)
        #expect(state.isSwitchEnabled)
    }

    @Test func theLastAccountOnCannotBeSwitchedOff() async throws {
        let controller = try await makeController()
        let work = try instance("work", in: controller)
        let main = try instance("main", in: controller)
        _ = InstancesSettingsSection.setOn(false, for: work, in: controller)
        let state = InstancesSettingsSection.rowState(for: main, in: controller)
        #expect(!state.isSwitchEnabled)
        #expect(state.switchHelp == "At least one account stays on.")
        #expect(InstancesSettingsSection.setOn(false, for: main, in: controller) == "At least one account stays on.")
        #expect(controller.isOn(main))
    }

    @Test func aSingleAccountIsTheLastOne() async throws {
        let controller = try await makeController(extra: [])
        let state = InstancesSettingsSection.rowState(for: controller.instances[0], in: controller)
        #expect(!state.isSwitchEnabled)
    }
}
