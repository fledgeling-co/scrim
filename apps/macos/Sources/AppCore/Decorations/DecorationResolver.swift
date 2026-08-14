import Foundation

/// Clause 6 — durable state to at most one `Badge`, plus an independent `Sharing`.
///
/// **The single-`Badge`-slot limit is a hard framework constraint** (`NSFileProviderItemDecoration.h`:
/// "Only the first badge is displayed"), so this function is the one place any future state gets to
/// displace kept-offline or needs-attention. Adding a case anywhere else is how R1 goes wrong: the
/// system would silently draw whichever identifier happened to be first in the array.
public enum DecorationResolver {
    /// Fixed precedence: needs-attention > kept-offline > none.
    ///
    /// A pinned file that is failing shows the failure. The pin is a promise the user made and the
    /// failure is a promise we are not keeping — and the pin is still discoverable elsewhere,
    /// while a failure nobody surfaces is a file that quietly never syncs.
    public static func badge(for input: DecorationInput) -> String? {
        if input.attention != nil { return ShippedDecorations.needsAttention.identifier }
        if input.isPinned { return ShippedDecorations.keptOffline.identifier }
        return nil
    }

    /// Independent of the `Badge` slot (clause 7), so an item may carry one of each.
    public static func sharing(for input: DecorationInput) -> String? {
        input.isSharedByMe ? ShippedDecorations.shared.identifier : nil
    }

    /// What the item returns from `decorations`. Badge first, then sharing — the order within one
    /// category is what macOS reads, and across categories it is only legibility.
    public static func decorations(for input: DecorationInput) -> [String] {
        [badge(for: input), sharing(for: input)].compactMap { $0 }
    }

    /// Every identifier this resolver can ever emit. AC6 asserts it equals the `Identifier` set in
    /// the shipped plist — an identifier the resolver returns and the bundle does not declare is
    /// an item claiming a decoration that does not exist.
    public static let emittableIdentifiers: Set<String> = [
        ShippedDecorations.keptOffline.identifier,
        ShippedDecorations.needsAttention.identifier,
        ShippedDecorations.shared.identifier,
    ]
}
