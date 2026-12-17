import Foundation
import DecanterCore

/// `decanter recipes [list]` and `decanter recipes run <recipe-id> [--bottle NAME]`
enum RecipesCommand {
    static func run(_ argv: [String], context: CLIContext) async throws {
        let args = try Arguments(argv)
        let sub = args.positional(0) ?? "list"
        switch sub {
        case "list", "ls":
            try args.validate(maxPositionals: 1)
            list()
        case "run", "install":
            try args.validate(options: ["bottle"], maxPositionals: 2)
            let recipeID = try args.require(1, "recipe id (see `decanter recipes`)")
            try await runRecipe(id: recipeID, bottleName: args.option("bottle"), context: context)
        default:
            throw UsageError("unknown recipes subcommand '\(sub)'")
        }
    }

    static func list() {
        let recipes = Recipe.bundled()
        if recipes.isEmpty {
            print("No recipes are bundled with this build.")
            return
        }
        let rows = recipes.map { r -> [String] in [r.id, r.name, r.summary] }
        printTable(headers: ["id", "name", "summary"], rows: rows)
    }

    static func runRecipe(id: String, bottleName: String?, context: CLIContext) async throws {
        let recipes = Recipe.bundled()
        guard let recipe = recipes.first(where: { $0.id.lowercased() == id.lowercased() }) else {
            throw CLIError("no recipe with id '\(id)' (see `decanter recipes`)")
        }
        let name = bottleName ?? recipe.name
        // Reuse a bottle with that name if there is one; otherwise the runner creates it.
        let existing = try? context.store.bottle(named: name)

        if let installer = recipe.installer {
            print("\(recipe.name): the installer is downloaded from \(installer.url.absoluteString)")
        }
        if let existing = existing {
            print("Using existing bottle “\(existing.name)”.")
        }

        let winetricks = Winetricks(paths: context.paths, launcher: context.launcher)
        let runner = RecipeRunner(store: context.store, launcher: context.launcher, winetricks: winetricks)
        let bottle = try await runner.run(recipe, bottleName: name, existing: existing, status: { step in
            print("==> \(step)")
        })
        print("\(recipe.name) is set up in bottle “\(bottle.name)”.")
        if let pinned = bottle.programs.first(where: { p in
            guard let launchPath = recipe.launchPath else { return false }
            return p.windowsPath.lowercased() == launchPath.lowercased()
        }) {
            print("Start it with: decanter run \(shellWord(bottle.name)) \(shellWord(pinned.windowsPath))")
        }
        if let notes = recipe.notes, !notes.isEmpty {
            print("")
            print(notes)
        }
    }

    /// Single-quotes a word for display when it contains anything but safe characters.
    static func shellWord(_ s: String) -> String {
        let safe = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_./:")
        if !s.isEmpty && s.allSatisfy({ safe.contains($0) }) {
            return s
        }
        return "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
