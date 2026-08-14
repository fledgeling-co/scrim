import Foundation
import SyncStore

/// The two entry points, meeting at one engine (clause 9, clause 10).
///
/// Clause 10 says no second implementation of eviction may exist in the host, and that is enforced
/// structurally: the Finder action and the storage panel's command row both reach `EvictionEngine`
/// through this one type, so there is no second caller-facing surface to diverge from.
///
/// The two entry points differ only in how they arrive. `performAction` already runs *in* the
/// extension; the menu bar cannot reach the extension at all — SCR-0008 routes every host-issued
/// intent through `HostStoring.enqueue`, and SCR-0010 clause 21 records that the
/// `NSFileProviderServicing` pair runs host → extension only. So the panel enqueues a
/// `freeUpSpace` row and this drains it.
public struct EvictionEntryPoints {
    private let domainId: String
    private let engine: EvictionEngine
    private let store: ExtensionStoring

    public init(domainId: String, engine: EvictionEngine, store: ExtensionStoring) {
        self.domainId = domainId
        self.engine = engine
        self.store = store
    }

    /// Clause 9 — the Finder custom action.
    ///
    /// **The `(Error?)` completion reports only whether the run was *started*.** It never encodes
    /// the run's outcome: `NSFileProviderCustomAction.performAction` is the fire-and-forget lane
    /// — "your extension performs the action without presenting any additional UI elements"
    /// (`claude-local.md` §3.3) — so an error passed here would be presented by Finder as a
    /// failure of the *action*, over a run that may have freed most of a tree. The outcome reaches
    /// the user by the other route: the run row is written to the shared store and the host
    /// presents it, at next launch if it was quit (A5).
    ///
    /// A start failure is a different thing and is reported: an action that could not begin has
    /// nothing to write and nothing the host could later show.
    public func performFreeUpSpace(
        itemIdentifiers: [String],
        completion: @escaping @Sendable (Error?) -> Void
    ) {
        let fileIds = itemIdentifiers.compactMap { DriveItemIdentifier(rawValue: $0)?.fileId }
        guard !fileIds.isEmpty else {
            // Nothing addressable in the selection. There is no run to report and nothing went
            // wrong, so the completion says so rather than drawing a Finder alert over a no-op.
            completion(nil)
            return
        }
        let engine = engine
        let domainId = domainId
        let store = store
        Task {
            do {
                // The run is started here and awaited only so its record lands; nothing about it
                // travels back through `completion`.
                _ = try await engine.freeUpSpace(targets: fileIds, trigger: .finderAction)
            } catch {
                // R22's shape, the same one `copyDriveLink` uses: a fire-and-forget action has no
                // user-visible error channel of its own, so a failure that has already escaped the
                // completion handler is recorded where the menu bar and diagnostics read from.
                _ = try? store.recordError(
                    domainId: domainId,
                    errorClass: .unknown,
                    fileId: nil,
                    message: "Scrim could not free up space for the selected items."
                )
            }
        }
        // Started. This is the whole of what the completion is permitted to say on the success
        // path, and it is said before the run finishes rather than after it.
        completion(nil)
    }

    /// Clause 10 — the menu-bar storage panel's "Free up space…", arriving as a command row.
    ///
    /// Every row is acknowledged, including one that could not be carried out: an unacknowledged
    /// row is retried forever by a queue that has no way to learn better (SCR-0019's drain took
    /// the same rule).
    @discardableResult
    public func drainCommands(limit: Int = 50) async throws -> [EvictionRunReport] {
        let pending = try store.commandPage(
            domainId: domainId,
            // SCR-0020 R7 — its own name only, for the reason SCR-0019's drain now reads only
            // its two: a newer build's unrecognised name would otherwise throw for the whole page.
            names: [.freeUpSpace],
            states: [.pending],
            after: nil,
            limit: limit
        )
        var reports: [EvictionRunReport] = []
        for command in pending where command.name == .freeUpSpace {
            guard let id = command.id else { continue }
            let targets = Self.targets(fromPayload: command.payload)
            guard !targets.isEmpty else {
                try store.acknowledgeCommand(
                    id: id,
                    state: .failed,
                    acknowledgement: "payload carries no fileIds"
                )
                continue
            }
            do {
                let report = try await engine.freeUpSpace(
                    targets: targets,
                    trigger: .storagePanel
                )
                reports.append(report)
                try store.acknowledgeCommand(
                    id: id,
                    state: .acknowledged,
                    // The run id, not a verdict. A caller reading the acknowledgement is pointed
                    // at the record rather than handed a summary that could disagree with it.
                    acknowledgement: report.run.runId
                )
            } catch {
                try store.acknowledgeCommand(
                    id: id,
                    state: .failed,
                    acknowledgement: String(describing: error)
                )
            }
        }
        return reports
    }

    /// The payload the storage panel writes: `{"fileIds": ["…"]}`.
    static func targets(fromPayload payload: String) -> [String] {
        guard let data = payload.data(using: .utf8),
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let fileIds = object["fileIds"] as? [String]
        else { return [] }
        return fileIds.filter { !$0.isEmpty }
    }

    /// The payload shape, written where it is read from, so the two cannot drift.
    public static func payload(fileIds: [String]) -> String {
        JSONStringPayload.encode(["fileIds": fileIds])
    }
}

enum JSONStringPayload {
    static func encode(_ object: [String: [String]]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object),
            let text = String(data: data, encoding: .utf8)
        else { return "{}" }
        return text
    }
}
