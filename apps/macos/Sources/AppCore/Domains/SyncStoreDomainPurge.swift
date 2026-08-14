import Foundation
import SyncStore

/// SCR-0001 R4a's `purgeDomain(_:)` is exactly this feature's `DomainPurging` (SCR-0004 clause
/// 16), so the conformance is the whole adapter.
///
/// This is the one place `AppCore` depends on `SyncStore`. The alternative — wiring the two
/// together in `AppMain` — would put the adapter outside `swift build`, and `Package.swift`
/// already records why nothing in this app is allowed to live only where Xcode compiles it.
extension HostStore: DomainPurging {}
