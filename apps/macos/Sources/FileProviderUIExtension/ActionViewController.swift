import AppCore
import AppKit
import AppUI
import FileProvider
import FileProviderUI
import Foundation
import SwiftUI
import SyncStore

/// R11/R23 — the one `FPUIActionExtensionViewController` subclass, for all four UI-bearing
/// actions.
///
/// **The shell is thin on purpose.** Every decision it makes — which screen, which figures,
/// whether to complete or cancel — lives in `AppCore`'s `UIActionCoordinator` and `AppUI`'s views,
/// because the system instantiating this class at all needs a registered domain and a signed
/// build. What can be asserted under `swift test` is everything except the instantiation.
///
/// It is an SPM target as well as an Xcode target, the same arrangement `FileProviderExtension`
/// uses, so `swift build` type-checks it rather than leaving the one file that decides what a
/// Finder sheet does outside the gate.
public final class ActionViewController: FPUIActionExtensionViewController {
    private var coordinator: UIActionCoordinator?
    private var hosted: NSViewController?

    /// The store handle and the domain this request belongs to, resolved lazily: an extension
    /// instance is created per request and opening the store in `init` would pay for it on paths
    /// that never read it.
    private var services: UIActionServices?

    /// The system creates one of these per request, so an unclosed store handle is a connection
    /// pool per right-click in a process that outlives any one of them.
    deinit {
        services?.store.close()
    }

    public override func prepare(forError error: Error) {
        present(.failure(message: (error as NSError).localizedDescription))
    }

    public override func prepare(
        forAction actionIdentifier: String,
        itemIdentifiers: [NSFileProviderItemIdentifier]
    ) {
        let services = resolveServices()
        let coordinator = UIActionCoordinator(
            handlers: Self.handlers(services: services),
            terminator: extensionContext
        )
        self.coordinator = coordinator

        // Open in Google Drive is the one action whose outcome is known before any view is shown:
        // the URL comes from the store and the host answers `openURL` immediately. It is handled
        // here rather than in the coordinator because `extensionContext.open` is the seam, and
        // the coordinator is deliberately free of the framework.
        if ActionIdentifier(rawValue: actionIdentifier) == .openInDrive {
            openInDrive(itemIdentifiers: itemIdentifiers, services: services, coordinator: coordinator)
            return
        }

        let entries = services?.entries(for: itemIdentifiers) ?? []
        let screen = coordinator.prepare(
            identifier: actionIdentifier,
            entries: entries,
            capacity: services?.capacity ?? Self.unknownCapacity,
            estimate: Self.estimate(for: entries)
        )
        present(screen)
    }

    private func openInDrive(
        itemIdentifiers: [NSFileProviderItemIdentifier],
        services: UIActionServices?,
        coordinator: UIActionCoordinator
    ) {
        guard let services else {
            present(.failure(message: "Scrim has no signed-in account for this location yet."))
            return
        }
        switch DriveLinkAction.resolve(
            itemIdentifiers,
            domainId: services.domainId,
            in: services.store
        ) {
        case let .success(resolved):
            // `-[NSExtensionContext openURL:completionHandler:]` — "asks the host to open a URL
            // on the extension's behalf". `FPUIActionExtensionContext` inherits it and does not
            // mark it unavailable, where it does mark `completeRequestReturningItems:`
            // unavailable, so the absence is meaningful. Whether it launches a browser from a
            // view service is still device work.
            extensionContext.open(resolved.url) { [weak self] success in
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.present(
                        coordinator.openInDriveFinished(
                            success: success,
                            itemName: resolved.itemName
                        )
                    )
                }
            }
        case let .failure(failure):
            present(.failure(message: failure.description))
        }
    }

    private func present(_ screen: ActionScreen) {
        let coordinator = self.coordinator
        let host = NSHostingController(
            rootView: ActionSheetChrome(
                screen: screen,
                confirm: { coordinator?.confirm() },
                cancel: { coordinator?.cancel() },
                acknowledge: { coordinator?.acknowledge() }
            )
        )
        hosted?.removeFromParent()
        hosted?.view.removeFromSuperview()
        hosted = host
        addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    // MARK: - Composition

    /// Nil until an account can be resolved for this domain, exactly as in the File Provider
    /// extension: reporting "not signed in" is honest where an empty selection would be a claim
    /// about the user's Drive.
    ///
    /// **The handle is host-role** (SCR-0019 clause 3). This process is a view service, not the
    /// sync engine: it reads the selection and records intent, and it has no business writing sync
    /// state. SCR-0001's split was written when the host app was the only host-role process; the
    /// FPUI extension joining that role is the clarification SCR-0019 asked for, and taking an
    /// extension-role handle here would put a second sync-state writer in front of a store that
    /// deliberately has one.
    private func resolveServices() -> UIActionServices? {
        if let services { return services }
        guard let domainIdentifier = extensionContext.domainIdentifier?.rawValue,
            let store = try? HostStore.open(
                locator: AppGroupLocator(groupIdentifier: SharedIdentifiers.appGroup)
            )
        else { return nil }
        let resolved = UIActionServices(domainId: domainIdentifier, store: store)
        services = resolved
        return resolved
    }

    private static func handlers(services: UIActionServices?) -> UIActionHandlers {
        UIActionHandlers(
            schedulePin: { entries in
                // Records intent; SCR-0019 owns the pin set itself. Writing pins from here would
                // put a second writer in front of a store this feature deliberately only gates.
                guard let services else { return }
                for entry in entries {
                    guard let parsed = DriveItemIdentifier(rawValue: entry.identifier.rawValue)
                    else { continue }
                    _ = try? services.store.enqueue(
                        Command(
                            domainId: services.domainId,
                            name: .pinRoot,
                            payload: services.payload(fileId: parsed.fileId)
                        )
                    )
                }
            },
            presentExport: { _ in },
            presentConflict: { _ in }
        )
    }

    /// A3's figures need a recursive subtree total the pin engine owns (A4), which does not exist
    /// yet. Until it does, the estimate is the sum of the known per-item sizes — exact for a
    /// selection of files, and a **floor** the moment a folder is in it, which is what `isExact`
    /// carries into the sheet so the copy cannot claim a total it does not have.
    static func estimate(for entries: [SelectionEntry]) -> PinnableEstimate {
        let pinnable = KeepOfflineSelection.split(entries).pinnable
        let known = pinnable.compactMap(\.byteCount)
        return PinnableEstimate(
            byteCount: known.reduce(0, +),
            itemCount: pinnable.count,
            isExact: known.count == pinnable.count
        )
    }

    /// With no volume reading, a pin cannot be shown to fit. Reporting zero free space blocks,
    /// which is the failure direction that does not fill someone's disk.
    static let unknownCapacity = DiskCapacity(freeBytes: 0, totalBytes: 0)
}

/// `FPUIActionExtensionContext` already declares both methods; the conformance is the whole
/// adapter.
extension FPUIActionExtensionContext: ActionRequestTerminating {}

/// The store handle and the domain this request belongs to.
struct UIActionServices {
    let domainId: String
    let store: HostStore

    func entries(for identifiers: [NSFileProviderItemIdentifier]) -> [SelectionEntry] {
        identifiers.compactMap { identifier in
            guard let parsed = DriveItemIdentifier(rawValue: identifier.rawValue),
                let row = try? store.item(domainId: domainId, fileId: parsed.fileId)
            else { return nil }
            return SelectionEntry(
                identifier: identifier,
                filename: row.name,
                isWorkspaceDoc: row.isWorkspaceDoc,
                // The pin set is SCR-0019's; until it writes one, nothing reads as covered and
                // Keep Offline is offered on everything — which is the `!= YES` reading the
                // predicate already takes.
                isPinned: false,
                byteCount: row.remoteSize
            )
        }
    }

    var capacity: DiskCapacity {
        DiskCapacity.measure(at: FileManager.default.homeDirectoryForCurrentUser)
            ?? ActionViewController.unknownCapacity
    }

    func payload(fileId: String) -> String {
        let escaped = fileId.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "{\"fileId\":\"\(escaped)\"}"
    }
}
