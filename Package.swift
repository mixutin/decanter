// swift-tools-version:5.9
import PackageDescription

// DecanterCore and the `decanter` CLI build on macOS and Linux (Linux is used for CI
// and tests only — running Windows programs is a macOS feature of this project).
// The SwiftUI app target exists only on macOS.

var products: [Product] = [
    .library(name: "DecanterCore", targets: ["DecanterCore"]),
    .executable(name: "decanter", targets: ["decanter"]),
]

var targets: [Target] = [
    .target(
        name: "DecanterCore",
        path: "Sources/DecanterCore",
        resources: [.copy("Recipes")]
    ),
    .executableTarget(
        name: "decanter",
        dependencies: ["DecanterCore"],
        path: "Sources/decanter"
    ),
    .testTarget(
        name: "DecanterCoreTests",
        dependencies: ["DecanterCore"],
        path: "Tests/DecanterCoreTests"
    ),
]

#if os(macOS)
products.append(.executable(name: "DecanterApp", targets: ["DecanterApp"]))
targets.append(
    .executableTarget(
        name: "DecanterApp",
        dependencies: ["DecanterCore"],
        path: "Sources/DecanterApp"
    )
)
#endif

let package = Package(
    name: "Decanter",
    platforms: [.macOS(.v13)],
    products: products,
    targets: targets
)
