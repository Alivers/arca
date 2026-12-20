// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Arca",
    platforms: [.macOS("27.0")],
    products: [
        .executable(name: "Arca", targets: ["Arca"]),
        // The `arca` command, also Arca's optional Terminal `docker` when linked under that name; bundled into
        // Arca.app by build-app.sh. Not named `arca`: on a case-insensitive disk that is the app's `Arca`.
        .executable(name: "arca-cli", targets: ["ArcaCLI"])
    ],
    // The only external package: YAML for compose files (`arca up`). Kept to patch releases of one minor version.
    dependencies: [
        .package(url: "https://github.com/jpsim/Yams.git", .upToNextMinor(from: "6.4.1"))
    ],
    targets: [
        .target(name: "ArcaCore", dependencies: [.product(name: "Yams", package: "Yams")]),
        .executableTarget(name: "Arca", dependencies: ["ArcaCore"]),
        .executableTarget(name: "ArcaCLI", dependencies: ["ArcaCore"]),
        .executableTarget(name: "ArcaChecks", dependencies: ["ArcaCore"], path: "Tests/ArcaCoreTests")
    ],
    swiftLanguageModes: [.v5]
)
