import XCTest
@testable import DecanterCore

final class RecipeTests: XCTestCase {
    func testBundledRecipesLoad() throws {
        let recipes = Recipe.bundled()
        let ids = Set(recipes.map { $0.id })
        XCTAssertEqual(ids, ["steam", "epic-games", "gog-galaxy", "notepad-plus-plus"])

        let names = recipes.map { $0.name.lowercased() }
        XCTAssertEqual(names, names.sorted())

        for recipe in recipes {
            XCTAssertNoThrow(try recipe.validate(), recipe.id)
            XCTAssertNil(recipe.installer?.sha256, recipe.id)
        }
    }

    func testEveryEmbeddedRecipeDecodes() throws {
        for json in BundledRecipes.json {
            XCTAssertNoThrow(try Recipe.decode(Data(json.utf8)))
        }
        XCTAssertEqual(Recipe.bundled().count, BundledRecipes.json.count)
    }

    func testSteamRecipe() throws {
        let steam = try XCTUnwrap(Recipe.bundled().first { $0.id == "steam" })
        XCTAssertEqual(steam.name, "Steam")
        XCTAssertEqual(steam.installer?.url.absoluteString,
                       "https://cdn.cloudflare.steamstatic.com/client/installer/SteamSetup.exe")
        XCTAssertEqual(steam.installer?.arguments, ["/S"])
        XCTAssertEqual(steam.winetricks, [])
        XCTAssertEqual(steam.settings?.windowsVersion, .win10)
        XCTAssertEqual(steam.settings?.msync, true)
        XCTAssertEqual(steam.launchPath, "C:\\Program Files (x86)\\Steam\\steam.exe")
    }

    func testOtherBundledRecipes() throws {
        let all = Recipe.bundled()
        let epic = try XCTUnwrap(all.first { $0.id == "epic-games" })
        XCTAssertEqual(epic.installer?.arguments, ["/qn"])
        XCTAssertEqual(epic.installer?.fileName, "EpicGamesLauncherInstaller.msi")
        XCTAssertEqual(epic.launchPath,
                       "C:\\Program Files (x86)\\Epic Games\\Launcher\\Portal\\Binaries\\Win64\\EpicGamesLauncher.exe")

        let gog = try XCTUnwrap(all.first { $0.id == "gog-galaxy" })
        XCTAssertNil(gog.installer)
        XCTAssertNotNil(gog.notes)

        let npp = try XCTUnwrap(all.first { $0.id == "notepad-plus-plus" })
        XCTAssertEqual(npp.installer?.url.absoluteString,
                       "https://github.com/notepad-plus-plus/notepad-plus-plus/releases/download/v8.7.1/npp.8.7.1.Installer.x64.exe")
        XCTAssertEqual(npp.installer?.arguments, ["/S"])
        XCTAssertEqual(npp.launchPath, "C:\\Program Files\\Notepad++\\notepad++.exe")
    }

    func testTolerantDecoding() throws {
        let json = """
        {"id": "mini", "name": "Mini", "settings": {"graphics": "dxvk"},
         "installer": {"url": "https://example.com/x.exe", "fileName": "x.exe"}}
        """
        let recipe = try Recipe.decode(Data(json.utf8))
        XCTAssertEqual(recipe.summary, "")
        XCTAssertEqual(recipe.winetricks, [])
        XCTAssertEqual(recipe.installer?.arguments, [])
        XCTAssertEqual(recipe.settings?.graphics, .dxvk)
        XCTAssertEqual(recipe.settings?.windowsVersion, BottleSettings().windowsVersion)
        XCTAssertNil(recipe.launchPath)
    }

    func testRoundTrip() throws {
        let original = Recipe(id: "x", name: "X", summary: "s",
                              settings: BottleSettings(windowsVersion: .win7),
                              winetricks: ["corefonts", "vcrun2022"],
                              installer: Recipe.Installer(url: URL(string: "https://example.com/a.msi")!,
                                                          fileName: "a.msi", sha256: "abc", arguments: ["/qn"]),
                              launchPath: "C:\\a\\b.exe", notes: "n")
        let data = try JSONEncoder().encode(original)
        XCTAssertEqual(try Recipe.decode(data), original)
    }

    func testValidationRejectsUnsafeRecipes() {
        func decode(_ json: String) throws -> Recipe { try Recipe.decode(Data(json.utf8)) }
        // Plain HTTP installer.
        XCTAssertThrowsError(try decode(
            #"{"id":"a","name":"A","installer":{"url":"http://example.com/x.exe","fileName":"x.exe"}}"#))
        // Path traversal in file name.
        XCTAssertThrowsError(try decode(
            #"{"id":"a","name":"A","installer":{"url":"https://example.com/x.exe","fileName":"../x.exe"}}"#))
        // Not an installer type.
        XCTAssertThrowsError(try decode(
            #"{"id":"a","name":"A","installer":{"url":"https://example.com/x.sh","fileName":"x.sh"}}"#))
        // Option-like winetricks verb.
        XCTAssertThrowsError(try decode(#"{"id":"a","name":"A","winetricks":["--force"]}"#))
        XCTAssertThrowsError(try decode(#"{"id":"a","name":"A","winetricks":["a;rm"]}"#))
        // Relative launch path.
        XCTAssertThrowsError(try decode(#"{"id":"a","name":"A","launchPath":"steam.exe"}"#))
        // Missing name.
        XCTAssertThrowsError(try decode(#"{"id":"a"}"#))
        // Valid minimal recipe.
        XCTAssertNoThrow(try decode(#"{"id":"a","name":"A","installer":null}"#))
    }

    func testWinetricksVerbValidationAndCommonVerbs() {
        XCTAssertTrue(Winetricks.isValidVerb("vcrun2022"))
        XCTAssertTrue(Winetricks.isValidVerb("csmt=on"))
        XCTAssertFalse(Winetricks.isValidVerb("-q"))
        XCTAssertFalse(Winetricks.isValidVerb("a b"))
        XCTAssertFalse(Winetricks.isValidVerb(""))
        XCTAssertFalse(Winetricks.isValidVerb("$(x)"))
        for verb in Winetricks.commonVerbs {
            XCTAssertTrue(Winetricks.isValidVerb(verb.id), verb.id)
        }
        XCTAssertEqual(Set(Winetricks.commonVerbs.map { $0.id }).count, Winetricks.commonVerbs.count)
    }

    func testWinetricksSpecEnvironment() {
        let root = URL(fileURLWithPath: "/tmp/decanter-wt-\(UUID().uuidString)", isDirectory: true)
        let bottle = Bottle(name: "B", url: root)
        let runtime = WineRuntime(id: "custom:/rt", name: "RT", kind: .custom,
                                  root: URL(fileURLWithPath: "/rt", isDirectory: true))
        let spec = Winetricks.spec(script: URL(fileURLWithPath: "/tools/winetricks"),
                                   verbs: ["corefonts"], bottle: bottle, runtime: runtime,
                                   base: ["PATH": "/usr/bin"])
        XCTAssertEqual(spec.executable.path, "/tools/winetricks")
        XCTAssertEqual(spec.arguments, ["-q", "corefonts"])
        XCTAssertEqual(spec.environment["WINE"], runtime.wineBinary.path)
        XCTAssertEqual(spec.environment["WINESERVER"], "/rt/bin/wineserver")
        XCTAssertEqual(spec.environment["WINEPREFIX"], bottle.prefixURL.path)
        XCTAssertEqual(spec.environment["WINETRICKS_LATEST_VERSION_CHECK"], "disabled")
        // Homebrew's folders come after the runtime's bin and before the inherited PATH, so
        // cabextract is found when the app was started from Finder.
        XCTAssertEqual(spec.environment["PATH"], "/rt/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin")
    }

    func testWinetricksNeedsCabextract() {
        XCTAssertFalse(Winetricks.needsCabextract(["win10", "csmt=on"]))
        XCTAssertTrue(Winetricks.needsCabextract(["win10", "vcrun2022"]))
        XCTAssertTrue(Winetricks.needsCabextract(["corefonts"]))
    }

    func testRecipeRunnerFolderName() {
        XCTAssertEqual(RecipeRunner.folderName(for: "steam"), "steam")
        XCTAssertEqual(RecipeRunner.folderName(for: "../x"), "---x")
        XCTAssertEqual(RecipeRunner.folderName(for: ""), "recipe")
    }

    func testNonHTTPSInstallerRecipesAreDropped() {
        let texts = [
            #"{"id":"plain","name":"Plain","installer":{"url":"http://example.com/x.exe","fileName":"x.exe"}}"#,
            #"{"id":"ftp","name":"FTP","installer":{"url":"ftp://example.com/x.exe","fileName":"x.exe"}}"#,
            #"{"id":"local","name":"Local","installer":{"url":"file:///tmp/x.exe","fileName":"x.exe"}}"#,
            #"{"id":"good","name":"Good","installer":{"url":"https://example.com/x.exe","fileName":"x.exe"}}"#,
        ]
        XCTAssertEqual(Recipe.bundled(from: texts).map { $0.id }, ["good"])
        XCTAssertFalse(Recipe.isAllowedInstallerURL(URL(string: "http://example.com/x.exe")!))
        XCTAssertFalse(Recipe.isAllowedInstallerURL(URL(fileURLWithPath: "/tmp/x.exe")))
        XCTAssertTrue(Recipe.isAllowedInstallerURL(URL(string: "https://example.com/x.exe")!))
        for recipe in Recipe.bundled() {
            if let installer = recipe.installer {
                XCTAssertEqual(installer.url.scheme, "https", recipe.id)
            }
        }
    }
}
