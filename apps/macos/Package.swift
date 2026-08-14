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
        .library(name: "SyncStore", targets: ["SyncStore"]),
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.11.0")
    ],
    targets: [
        // SCR-0004 clause 16 needs SCR-0001's host-role `purgeDomain(_:)`, so the adapter
        // (`Domains/SyncStoreDomainPurge.swift`) needs both modules in scope. Wiring it in
        // AppMain instead would put it where only Xcode compiles it, outside this gate.
        .target(name: "AppCore", dependencies: ["SyncStore"], path: "Sources/AppCore"),
        // SwiftUI screens live in the package (not AppMain) so `swift build` compiles
        // them — a view written into AppMain is only ever compiled by Xcode and would
        // ship outside the gate.
        .target(name: "AppUI", dependencies: ["AppCore"], path: "Sources/AppUI"),
        .target(
            name: "SyncStore",
            dependencies: [.product(name: "GRDB", package: "GRDB.swift")],
            path: "Sources/SyncStore"
        ),
        // SCR-0004 R1 — the File Provider extension's principal class. It is an SPM target as
        // well as an Xcode target so `swift build` type-checks it: the Xcode extension target
        // compiles these sources directly and does not link this product, so nothing is built
        // twice into one binary. Without it the one file that decides whether a domain can mount
        // at all would be the only source in the repo outside the gate.
        .target(name: "FileProviderExtension", path: "Sources/FileProviderExtension"),
        // Second OS process for the cross-process advisory-lock test (SCR-0002 A11b).
        .executableTarget(name: "ScrimLockProbe", path: "Sources/ScrimLockProbe"),
        // Multi-process fixture driven by the SPM tests (AC3) and by the entitled
        // spike harness (R1/AC4). Unsandboxed here by construction — see
        // docs/spikes/SCR-0001-wal-spike.md for what that can and cannot prove.
        .executableTarget(
            name: "SyncStoreSpikeHelper",
            dependencies: ["SyncStore"],
            path: "Sources/SyncStoreSpikeHelper"
        ),
        .testTarget(
            name: "AppCoreTests",
            dependencies: ["AppCore", "ScrimLockProbe"],
            path: "Tests/AppCoreTests"
        ),
        .testTarget(name: "AppUITests", dependencies: ["AppUI"], path: "Tests/AppUITests"),
        .testTarget(
            name: "SyncStoreTests",
            dependencies: ["SyncStore"],
            path: "Tests/SyncStoreTests",
            // AC9's negative-compilation fixture must NOT be built by this target — the whole point
            // is that it fails to compile. `scripts/check-host-role-negative-compile.sh` stages and
            // type-checks it.
            exclude: ["Fixtures"]
        ),
    ]
)
