import Foundation
import SyncStore

/// The data source a host that cannot open the shared store falls back to.
///
/// It reports nothing rather than zero, because "we could not read it" and "there is none" are
/// different claims. The status item then derives `signed-out`, which is what a Mac with no account
/// configured actually is.
public struct EmptyMenuBarDataSource: MenuBarDataSource {
    public init() {}
    public func accounts() throws -> [AccountRecord] { [] }
    public func transfers(domainID: String) throws -> [Transfer] { [] }
    public func itemName(domainID: String, fileID: String) throws -> String? { nil }
    public func pinOccupancy(domainID: String) throws -> [PinOccupancy] { [] }
    public func errors(domainID: String) throws -> [ErrorRecord] { [] }
    public func itemCount(domainID: String) throws -> Int { 0 }
    public func lastCompletedAt(domainID: String) throws -> Date? { nil }
}
