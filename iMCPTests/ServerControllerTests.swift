import XCTest

@testable import iMCP

/// The controller applies every switch write itself, with no view involved,
/// in the order the writes were made.
@MainActor
final class ServerControllerTests: XCTestCase {
    actor RecordingService: Service {
        private(set) var changes: [Bool] = []

        nonisolated let tools: [Tool] = []

        func enablementDidChange(enabled: Bool) async {
            changes.append(enabled)
        }
    }

    private func makeController(defaults: UserDefaults, entries: [ServiceEntry] = []) -> ServerController {
        ServerController(
            networkManager: makeServerNetworkManager(
                storage: InMemoryKeychainItem(failSave: true).pairedClientStorage,
                prompt: { _ in .denied }
            ),
            entries: entries,
            defaults: defaults
        )
    }

    func testEverySwitchWriteReachesTheGateAndTheServiceInOrder() async throws {
        let defaults = makeTemporaryDefaults()
        let service = RecordingService()
        let entry = ServiceEntry(
            service: service,
            kind: .utilities,
            enabledKey: "utilitiesEnabled",
            defaultEnabled: true
        )
        let controller = makeController(defaults: defaults, entries: [entry])
        let utilities = try XCTUnwrap(controller.serviceSwitches.first { $0.id == .utilities })

        await controller.settle()
        var gate = await controller.networkManager.enabledServices
        XCTAssertTrue(gate.contains(utilities.id), "Utilities is on by default")

        utilities.isEnabled = false
        utilities.isEnabled = true
        utilities.isEnabled = false
        await controller.settle()

        gate = await controller.networkManager.enabledServices
        XCTAssertFalse(gate.contains(utilities.id))
        XCTAssertEqual(defaults.object(forKey: "utilitiesEnabled") as? Bool, false)
        let changes = await service.changes
        XCTAssertEqual(changes, [true, false, true, false])
    }

    func testTheMasterSwitchIsSavedUnderItsKey() async {
        let defaults = makeTemporaryDefaults()
        let controller = makeController(defaults: defaults)
        XCTAssertTrue(controller.isServerEnabled, "On by default")

        controller.isServerEnabled = false
        await controller.settle()

        XCTAssertEqual(defaults.object(forKey: "isEnabled") as? Bool, false)
        XCTAssertFalse(makeController(defaults: defaults).isServerEnabled)
    }

    func testAServiceIsEnabledOnlyWhileItsSwitchIs() async throws {
        let entry = ServiceEntry(
            service: RecordingService(),
            kind: .location,
            enabledKey: "locationEnabled",
            defaultEnabled: false
        )
        let controller = makeController(defaults: makeTemporaryDefaults(), entries: [entry])
        let location = try XCTUnwrap(controller.serviceSwitches.first)

        location.isEnabled = true
        XCTAssertEqual(controller.enabledServices, [.location])
        location.isEnabled = false
        XCTAssertEqual(controller.enabledServices, [])
        await controller.settle()
    }
}
