// swift-tools-version: 5.9
// Testable app logic lives here (SPM) so `swift test` runs without Xcode signing;
// the signable .app is wired by project.yml (XcodeGen).
import PackageDescription

let package = Package(
    name: "ScrimPackage",
    defaultLocalization: "en",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "AppCore", targets: ["AppCore"]),
        .library(name: "AppUI", targets: ["AppUI"]),
        .library(name: "SyncStore", targets: ["SyncStore"]),
        .library(name: "AppComposition", targets: ["AppComposition"]),
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.11.0")
    ],
    targets: [
        // SCR-0004 clause 16 needs SCR-0001's host-role `purgeDomain(_:)`, so the adapter
        // (`Domains/SyncStoreDomainPurge.swift`) needs both modules in scope. Wiring it in
        // AppMain instead would put it where only Xcode compiles it, outside this gate.
        // SCR-0008 clause 26: the menu bar's models map the shared store's row types directly. A
        // parallel model layer would be a second source of truth for the same rows, and the mapping
        // between them is where drift lives.
        .target(name: "AppCore", dependencies: ["SyncStore"], path: "Sources/AppCore"),
        // SwiftUI screens live in the package (not AppMain) so `swift build` compiles
        // them — a view written into AppMain is only ever compiled by Xcode and would
        // ship outside the gate. The String Catalog ships here for the same reason: a catalog in
        // the app target is compiled only by Xcode, so SCR-0008 AC16's lint would run outside the
        // gate (a deliberate divergence from that spec's clause 27, recorded in plan-SCR-0008).
        .target(
            name: "AppUI",
            dependencies: ["AppCore"],
            path: "Sources/AppUI",
            resources: [.process("Resources")]
        ),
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
        //
        // SCR-0005 added the AppCore/SyncStore dependencies, which the *Xcode* target has carried
        // since it was created (`project.yml` lists both products): the enumerators live in
        // AppCore so `swift test` can drive them, and the principal class looks them up.
        .target(
            name: "FileProviderExtension",
            dependencies: ["AppCore", "SyncStore"],
            path: "Sources/FileProviderExtension"
        ),
        // SCR-0010 — the FileProviderUI extension's principal class, an SPM target as well as an
        // Xcode target for exactly the reason `FileProviderExtension` is: the class that decides
        // what a Finder action sheet does, and how the request terminates, must not be the one
        // file in this feature outside the gate. `FileProviderUI` resolves on the bare toolchain
        // (verified 2026-08-15), so this costs nothing.
        .target(
            name: "FileProviderUIExtension",
            dependencies: ["AppCore", "AppUI", "SyncStore"],
            path: "Sources/FileProviderUIExtension"
        ),
        // AC2's deliverable. `NSPredicate(format:)` raises `NSInvalidArgumentException` on a
        // malformed format string and Swift cannot catch an `NSException`, so without this the
        // criterion either crashes the test process or passes vacuously — and a rule that fails to
        // parse hides its action silently, which is the failure mode this whole feature is
        // arranged around.
        .target(name: "PredicateExceptionShim", path: "Sources/PredicateExceptionShim"),
        // Second OS process for the cross-process advisory-lock test (SCR-0002 A11b).
        .executableTarget(name: "ScrimLockProbe", path: "Sources/ScrimLockProbe"),        // Multi-process fixture driven by the SPM tests (AC3) and by the entitled
        // spike harness (R1/AC4). Unsandboxed here by construction — see
        // docs/spikes/SCR-0001-wal-spike.md for what that can and cannot prove.
        .executableTarget(
            name: "SyncStoreSpikeHelper",
            dependencies: ["SyncStore"],
            path: "Sources/SyncStoreSpikeHelper"
        ),
        // SCR-0015 — the recursive-offline measurement spike. **Nothing here ships** (R22): it is
        // not a dependency of AppCore, AppUI, AppMain or FileProviderExtension, and every source
        // opens `#if SCRIM_PIN_SPIKE`, which `project.yml` defines under Debug only.
        //
        // A separate target rather than AppCore is a deliberate divergence from R17, in one
        // direction. R17 wants the logic where `swift test` reaches it; R1 forbids spike code in
        // the shipping app, and AppCore ships. A target SPM always compiles and Release compiles to
        // nothing keeps both. It depends on SyncStore only for `StoreConfiguration` — the spike's
        // database is its own file with its own tables and adds no migration to the shipping
        // schema.
        .target(
            name: "PinSpike",
            dependencies: ["SyncStore"],
            path: "Sources/PinSpike",
            swiftSettings: [.define("SCRIM_PIN_SPIKE")]
        ),
        // The corpus generator (R3). Foundation only — no AppCore, no SyncStore, no PinSpike. The
        // independence is the point of the target: a manifest written by the code under test is
        // the self-computed floor AC6 exists to refuse, so a source scan asserts the isolation.
        .executableTarget(name: "ScrimPinCorpus", path: "Sources/ScrimPinCorpus"),
        // Second OS process for the transfer-log durability test. It `SIGKILL`s itself rather than
        // exiting, so the log is re-read from a process that never closed it — the only way to tell
        // an `fsync`-per-record log from one that flushes on close, and R12's duplicate count is
        // computed entirely from that file.
        .executableTarget(
            name: "ScrimPinLogProbe",
            dependencies: ["PinSpike"],
            path: "Sources/ScrimPinLogProbe",
            swiftSettings: [.define("SCRIM_PIN_SPIKE")]
        ),
        // SCR-0020 — the host's composition root. It is a package target rather than part of
        // `AppMain` for the reason `AppUI` is one, and the reason matters more here than anywhere
        // else in the repo: there is no `AppMain` target at all, so `swift build` never compiles
        // `App.swift` and `swift test` can never reach it. Putting the one file that makes
        // nineteen merged items reachable outside the only gate this project runs would be the
        // same shape as the defect SCR-0020 exists to fix.
        .target(
            name: "AppComposition",
            dependencies: ["AppCore", "SyncStore"],
            path: "Sources/AppComposition"
        ),
        .testTarget(
            name: "AppCoreTests",
            // SCR-0005 wired `enumerator(for:request:)` on the principal class, so the test
            // target links it: that method is the one item behaviour the extension implements,
            // and leaving it untested would put it back outside the gate.
            dependencies: [
                "AppCore", "FileProviderExtension", "FileProviderUIExtension",
                "PredicateExceptionShim", "ScrimLockProbe", "SyncStore",
            ],
            path: "Tests/AppCoreTests"
        ),
        .testTarget(
            name: "AppUITests",
            dependencies: ["AppUI", "SyncStore"],
            path: "Tests/AppUITests"
        ),
        // SCR-0020 AC1's lane. It links **both** roots, because the reachability assertion is
        // over their union: the host builds `DomainCoordinator` and `LaunchOrphanSweep`, and the
        // extension's `init(domain:)` builds `DeltaLoop`, `ThumbnailService` and `CommandDrain`.
        // A test that could see only one root would report the other's coordinators as missing.
        .testTarget(
            name: "AppCompositionTests",
            dependencies: ["AppComposition", "AppCore", "FileProviderExtension", "SyncStore"],
            path: "Tests/AppCompositionTests"
        ),
        .testTarget(
            name: "SyncStoreTests",
            dependencies: ["SyncStore"],
            path: "Tests/SyncStoreTests",
            // AC9's negative-compilation fixture must NOT be built by this target — the whole point
            // is that it fails to compile. `scripts/check-host-role-negative-compile.sh` stages and
            // type-checks it.
            exclude: ["Fixtures"]
        ),
        // SCR-0015. Carries the same `SCRIM_PIN_SPIKE` define as the target under test, so the
        // gate always compiles and drives the spike even though Release compiles it to nothing.
        .testTarget(
            name: "PinSpikeTests",
            dependencies: ["PinSpike", "SyncStore", "ScrimPinLogProbe"],
            path: "Tests/PinSpikeTests",
            swiftSettings: [.define("SCRIM_PIN_SPIKE")]
        ),
    ]
)
