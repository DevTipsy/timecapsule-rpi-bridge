// swift-tools-version:5.10
// App Mac du pont Time Capsule : icône dans la barre des menus, découverte du Pi par Bonjour,
// tableau de bord dans une fenêtre et notifications. Construite par macos/build-app.sh.
import PackageDescription

let package = Package(
    name: "TimeCapsuleBridge",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(name: "TimeCapsuleBridge", path: "Sources")
    ]
)
