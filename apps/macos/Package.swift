// swift-tools-version: 5.9
// Testable app logic lives here (SPM) so `swift test` runs without Xcode signing;
// the signable .app is wired by project.yml (XcodeGen).
import PackageDescription

let package = Package(
    name: "ScrimPackage",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "AppCore", targets: ["AppCore"]),
        .library(name: "AppUI", targets: ["AppUI"]),
    ],
    targets: [
        .target(name: "AppCore", path: "Sources/AppCore"),
        // SwiftUI screens live in the package (not AppMain) so `swift build` compiles
        // them — a view written into AppMain is only ever compiled by Xcode and would
        // ship outside the gate.
        .target(name: "AppUI", dependencies: ["AppCore"], path: "Sources/AppUI"),
        // Second OS process for the cross-process advisory-lock test (spec A11b).
        .executableTarget(name: "ScrimLockProbe", path: "Sources/ScrimLockProbe"),
        .testTarget(
            name: "AppCoreTests",
            dependencies: ["AppCore", "ScrimLockProbe"],
            path: "Tests/AppCoreTests"
        ),
        .testTarget(name: "AppUITests", dependencies: ["AppUI"], path: "Tests/AppUITests"),
    ]
)
