import XCTest
@testable import DecanterCore

final class WineEnvironmentTests: XCTestCase {
    private var root: URL!
    private var runtime: WineRuntime!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("decanter-wineenv-\(UUID().uuidString)", isDirectory: true)
        let runtimeRoot = root.appendingPathComponent("wine", isDirectory: true)
        try FileManager.default.createDirectory(at: runtimeRoot.appendingPathComponent("bin", isDirectory: true),
                                                withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: runtimeRoot.appendingPathComponent("lib", isDirectory: true),
                                                withIntermediateDirectories: true)
        runtime = WineRuntime(id: "custom:test", name: "Test Wine", version: "10.0", kind: .custom, root: runtimeRoot)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func makeBottle(_ settings: BottleSettings = BottleSettings()) -> Bottle {
        Bottle(name: "Test", settings: settings, url: root.appendingPathComponent("Bottles/Test", isDirectory: true))
    }

    private let base: [String: String] = [
        "PATH": "/usr/bin:/bin",
        "HOME": "/home/tester",
        "DYLD_FALLBACK_LIBRARY_PATH": "/opt/lib",
        "WINEARCH": "win32",
        "WINEDLLOVERRIDES": "stale=n",
    ]

    func testDefaults() {
        let bottle = makeBottle()
        let env = WineEnvironment.make(bottle: bottle, runtime: runtime, base: base)
        let libPaths = runtime.libraryDirectories.map { $0.path }
        XCTAssertEqual(libPaths.count, 1)

        XCTAssertEqual(env["WINEPREFIX"], bottle.prefixURL.path)
        XCTAssertEqual(env["WINEDEBUG"], "-all")
        XCTAssertNil(env["WINEARCH"])
        XCTAssertEqual(env["WINEMSYNC"], "1")
        XCTAssertNil(env["WINEESYNC"])
        XCTAssertNil(env["MTL_HUD_ENABLED"])
        XCTAssertNil(env["DXVK_ASYNC"])
        XCTAssertNil(env["WINED3DMETAL"])
        XCTAssertNil(env["WINEDLLOVERRIDES"])
        XCTAssertEqual(env["DYLD_FALLBACK_LIBRARY_PATH"], libPaths[0] + ":/opt/lib")
        XCTAssertEqual(env["PATH"], runtime.binDirectory.path + ":/usr/bin:/bin")
        XCTAssertEqual(env["HOME"], "/home/tester")
    }

    func testPathFallbackWhenBaseHasNone() {
        let env = WineEnvironment.make(bottle: makeBottle(), runtime: runtime, base: [:])
        XCTAssertEqual(env["PATH"], runtime.binDirectory.path + ":" + WineEnvironment.defaultPath)
        XCTAssertEqual(env["DYLD_FALLBACK_LIBRARY_PATH"],
                       (runtime.libraryDirectories.map { $0.path } + WineEnvironment.defaultDyldFallbackLibraryPath)
                        .joined(separator: ":"))
    }

    func testWin32EsyncHUD() {
        let settings = BottleSettings(arch: .win32, esync: true, msync: false, metalHUD: true)
        let env = WineEnvironment.make(bottle: makeBottle(settings), runtime: runtime, base: base)
        XCTAssertEqual(env["WINEARCH"], "win32")
        XCTAssertEqual(env["WINEESYNC"], "1")
        XCTAssertNil(env["WINEMSYNC"])
        XCTAssertEqual(env["MTL_HUD_ENABLED"], "1")
    }

    func testDXVK() {
        let settings = BottleSettings(graphics: .dxvk, dxvkAsync: true, dllOverrides: ["dinput8": "n,b"])
        let env = WineEnvironment.make(bottle: makeBottle(settings), runtime: runtime, base: base)
        XCTAssertEqual(env["WINEDLLOVERRIDES"], "d3d9,d3d10core,d3d11,dxgi=n,b;dinput8=n,b")
        XCTAssertEqual(env["DXVK_ASYNC"], "1")
        XCTAssertNil(env["WINED3DMETAL"])

        var noAsync = settings
        noAsync.dxvkAsync = false
        XCTAssertNil(WineEnvironment.make(bottle: makeBottle(noAsync), runtime: runtime, base: base)["DXVK_ASYNC"])
    }

    func testD3DMetal() {
        let settings = BottleSettings(graphics: .d3dmetal)
        let env = WineEnvironment.make(bottle: makeBottle(settings), runtime: runtime, base: base)
        XCTAssertEqual(env["WINEDLLOVERRIDES"], "dxgi,d3d11,d3d12=n,b")
        XCTAssertEqual(env["WINED3DMETAL"], "1")
        XCTAssertNil(env["DXVK_ASYNC"])
    }

    func testDllOverridesValue() {
        XCTAssertNil(WineEnvironment.dllOverridesValue(for: BottleSettings()))
        XCTAssertEqual(WineEnvironment.dllOverridesValue(for: BottleSettings(dllOverrides: ["b": "n", "a": "b"])),
                       "a=b;b=n")
    }

    func testOverridesOrder() {
        let settings = BottleSettings(wineDebug: "-all", environment: ["WINEDEBUG": "+relay", "FOO": "settings"])
        let env = WineEnvironment.make(bottle: makeBottle(settings), runtime: runtime, base: base,
                                       extra: ["FOO": "extra", "WINEPREFIX": "/custom"])
        XCTAssertEqual(env["WINEDEBUG"], "+relay")
        XCTAssertEqual(env["FOO"], "extra")
        XCTAssertEqual(env["WINEPREFIX"], "/custom")
    }
}
