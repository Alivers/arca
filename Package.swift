// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Arca",
    platforms: [.macOS("27.0")],
    products: [
        .executable(name: "Arca", targets: ["Arca"]),
        // The optional Terminal `docker` (build, push, tag → container); bundled into Arca.app by build-app.sh.
        .executable(name: "arca-docker", targets: ["ArcaDocker"])
    ],
    targets: [
        .target(name: "ArcaCore"),
        .executableTarget(name: "Arca", dependencies: ["ArcaCore"]),
        .executableTarget(name: "ArcaDocker", dependencies: ["ArcaCore"]),
        .executableTarget(name: "ArcaChecks", dependencies: ["ArcaCore"], path: "Tests/ArcaCoreTests")
    ],
    swiftLanguageModes: [.v5]
)
