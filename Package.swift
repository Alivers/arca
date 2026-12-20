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
    targets: [
        .target(name: "ArcaCore"),
        .executableTarget(name: "Arca", dependencies: ["ArcaCore"]),
        .executableTarget(name: "ArcaCLI", dependencies: ["ArcaCore"]),
        .executableTarget(name: "ArcaChecks", dependencies: ["ArcaCore"], path: "Tests/ArcaCoreTests")
    ],
    swiftLanguageModes: [.v5]
)
