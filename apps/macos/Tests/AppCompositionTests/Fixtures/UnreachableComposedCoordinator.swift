import AppCore
import Foundation

/// SCR-0020 AC1's **negative control**.
///
/// - Composition: host
///
/// It is marked as composed and is deliberately constructed nowhere. The reachability test scans
/// this directory as a second discovery root and asserts that exactly this type comes back
/// missing: a gate that reports nothing when nothing is wrong and also reports nothing when
/// something is wrong has not been shown to read anything at all.
///
/// It lives in the test target rather than in `Sources/` on purpose — a marked-and-unbuilt type
/// in the shipping sources would make the real assertion fail, which is what it is for.
struct UnreachableComposedCoordinator {
    let neverBuilt = true
}
