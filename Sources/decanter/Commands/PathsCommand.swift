import Foundation
import DecanterCore

/// `decanter paths`
enum PathsCommand {
    static func run(_ argv: [String]) throws {
        let args = try Arguments(argv)
        try args.validate(maxPositionals: 0)
        let paths = DecanterPaths.default
        let rows: [[String]] = [
            ["root", paths.root.path],
            ["bottles", paths.bottlesRoot.path],
            ["runtimes", paths.runtimesRoot.path],
            ["logs", paths.logsRoot.path],
            ["downloads", paths.downloadsRoot.path],
            ["tools", paths.toolsRoot.path],
            ["preferences", paths.preferencesURL.path],
        ]
        printTable(headers: ["name", "path"], rows: rows)
    }
}
