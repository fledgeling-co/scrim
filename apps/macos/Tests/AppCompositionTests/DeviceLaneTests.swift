import XCTest

/// SCR-0020 AC7 and AC8 — the two criteria this lane cannot make, present and skipped by name.
///
/// They are here rather than absent because a criterion with no test is indistinguishable from a
/// criterion nobody thought about. Roughly sixty tests across this fleet are waiting on the same
/// signed, entitled, domain-registered build; these two join them.
final class DeviceLaneTests: XCTestCase {
    /// AC7 — sign-in produces a Finder location: `add` is called and `getDomains()` returns it.
    ///
    /// `NSFileProviderManager.add` needs `com.apple.developer.fileprovider.testing-mode` or a
    /// registered provider inside an installed, signed application. An SPM test process is
    /// neither, and `RecordingDomainManager` proving that `registerDomain(for:)` calls `add`
    /// (asserted in `CompositionRootTests`) is a statement about our code, not about the system.
    func testSignInProducesAFinderLocation() throws {
        throw XCTSkip(
            """
            [ENTITLED] Domain registration needs a signed, entitled build; \
            `NSFileProviderManager.add` is refused in an SPM test process. The composition side \
            is covered by `CompositionRootTests.testTheRecorderSeesADomainMutationWhereOneHappens`.
            """
        )
    }

    /// AC8 — quit the agent with a transfer in flight; the transfer continues.
    ///
    /// This is R9's real claim and no SPM test can make it: it needs two live processes, a
    /// registered domain and a running transfer. What this lane *can* assert is that termination
    /// issues no domain mutation, which `CompositionRootTests.testBuildingAndDroppingTheGraphRunsNoDomainMutation`
    /// does against a recorder — the prohibition, not the continuation.
    func testQuittingTheAgentDoesNotStopAnInFlightTransfer() throws {
        throw XCTSkip(
            """
            [ENTITLED] Needs a registered domain, a live File Provider extension process and a \
            transfer in flight. The prohibition half (no disconnect, no removal, no domain \
            mutation at termination) is asserted in `CompositionRootTests`.
            """
        )
    }
}
