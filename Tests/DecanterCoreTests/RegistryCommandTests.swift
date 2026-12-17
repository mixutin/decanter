import XCTest
@testable import DecanterCore

final class RegistryCommandTests: XCTestCase {
    func testAdd() {
        XCTAssertEqual(RegistryCommand.add(key: "HKCU\\Software\\Wine", value: "Version", data: "win10"),
                       ["reg", "add", "HKCU\\Software\\Wine", "/v", "Version", "/t", "REG_SZ", "/d", "win10", "/f"])
        XCTAssertEqual(RegistryCommand.add(key: "K", value: "V", type: "REG_DWORD", data: "1"),
                       ["reg", "add", "K", "/v", "V", "/t", "REG_DWORD", "/d", "1", "/f"])
    }

    func testDelete() {
        XCTAssertEqual(RegistryCommand.delete(key: "K", value: "V"), ["reg", "delete", "K", "/v", "V", "/f"])
    }

    func testCommandsForSettings() {
        var settings = BottleSettings(windowsVersion: .win7, retinaMode: true)
        XCTAssertEqual(RegistryCommand.commands(for: settings), [
            ["reg", "add", "HKCU\\Software\\Wine", "/v", "Version", "/t", "REG_SZ", "/d", "win7", "/f"],
            ["reg", "add", "HKCU\\Software\\Wine\\Mac Driver", "/v", "RetinaMode", "/t", "REG_SZ", "/d", "y", "/f"],
        ])
        settings.retinaMode = false
        settings.windowsVersion = .win11
        let commands = RegistryCommand.commands(for: settings)
        XCTAssertEqual(commands.count, 2)
        XCTAssertEqual(commands[0][8], "win11")
        XCTAssertEqual(commands[1][8], "n")
    }
}
