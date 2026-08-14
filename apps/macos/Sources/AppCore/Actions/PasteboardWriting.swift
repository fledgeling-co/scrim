import AppKit
import Foundation

/// The general pasteboard, behind a seam.
///
/// **Copy Drive Link writes it from `performAction` directly** (R21, settled in review Q5). An
/// earlier draft routed both link actions through the host app over an extension→host channel no
/// spec owned, on the assumption that an App Extension sandbox permits neither the pasteboard nor
/// URL activation. Do not reintroduce it: SCR-0008 owns the fallback if a device check shows the
/// assumption was right after all.
///
/// Whether `NSPasteboard.general` is in fact writable from the `fileproviderd` sandbox is the
/// un-cited arm of that decision and stays device-gated. This protocol is where it fails closed:
/// a refused write returns `false`, and the caller records an error row rather than reporting a
/// copy that did not happen.
public protocol PasteboardWriting: Sendable {
    /// True if the string reached the pasteboard.
    func write(_ string: String) -> Bool
}

public struct GeneralPasteboard: PasteboardWriting {
    public init() {}

    public func write(_ string: String) -> Bool {
        let pasteboard = NSPasteboard.general
        // `clearContents` is required before a write and returns the new change count; it is the
        // one mutation this feature makes to the pasteboard, and only on a path that is about to
        // write. A failed write must leave the pasteboard untouched (R22/AC16), which is why
        // nothing here clears speculatively.
        pasteboard.clearContents()
        return pasteboard.setString(string, forType: .string)
    }
}

/// Records writes instead of making them, and can be told to refuse — AC16's stub.
public final class RecordingPasteboard: PasteboardWriting, @unchecked Sendable {
    private let lock = NSLock()
    private var strings: [String] = []
    private let succeeds: Bool

    public init(succeeds: Bool = true) {
        self.succeeds = succeeds
    }

    public func write(_ string: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        // A refused write records nothing: the assertion "the pasteboard was left unmodified"
        // has to be able to fail, and it cannot if a refusal still appends.
        guard succeeds else { return false }
        strings.append(string)
        return true
    }

    public var written: [String] {
        lock.lock()
        defer { lock.unlock() }
        return strings
    }
}
