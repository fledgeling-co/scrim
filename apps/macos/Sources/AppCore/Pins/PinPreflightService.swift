#if canImport(FileProvider)
    import FileProvider
    import Foundation
    import SyncStore

    /// R26 — the vended service the pre-flight asks for its figures.
    ///
    /// It runs **caller → extension**, which is the direction this needs: the FileProviderUI
    /// extension is a third process with a host-role store handle, and the listing that turns a
    /// floor into a total belongs to the process that owns the Drive client. This deliberately
    /// avoids SCR-0010's Q7 extension→host gap, which points the other way.
    ///
    /// Scalars rather than a dictionary, because an XPC reply carrying a collection needs an
    /// allowed-class list that a fourth figure would silently outgrow.
    @objc public protocol ScrimPinPreflightServicing {
        func pinnableSize(
            forFileId fileId: String,
            reply: @escaping (Int64, Int, Int, Bool) -> Void
        )
    }

    public enum ScrimPinPreflight {
        /// Reverse-DNS under the app's own identifier, like every other identifier this product
        /// mints.
        public static let serviceName = NSFileProviderServiceName("scrim.fledgeling.app.pinPreflight")
    }

    /// What the client actually talks to. A protocol so the fallback in `PinPreflightClient` is
    /// assertable without an XPC connection, which needs a signed build with both extensions
    /// installed.
    public protocol PinPreflightTransporting: Sendable {
        func pinnableSize(root: String) async throws -> PinnableSizeResult
    }

    /// R26 — the pre-flight's figures, from the extension where it can reach it and from the store
    /// where it cannot.
    ///
    /// **The fallback is a floor and says so.** `isExact == false` never softens a block: a floor
    /// already over the threshold blocks now, because the true figure can only be larger (R25).
    /// What it must never do is make a network call from this process — a second Drive client in a
    /// view service would duplicate the quota accounting and the backoff SCR-0005 owns.
    public struct PinPreflightClient: PinnableSizing, @unchecked Sendable {
        private let transport: PinPreflightTransporting?
        private let fallback: PinnableSizing

        public init(transport: PinPreflightTransporting?, fallback: PinnableSizing) {
            self.transport = transport
            self.fallback = fallback
        }

        public func pinnableSize(root: String) async throws -> PinnableSizeResult {
            guard let transport else { return try await fallback.pinnableSize(root: root) }
            do {
                return try await transport.pinnableSize(root: root)
            } catch {
                // Unreachable service, not a failed pre-flight: the user still gets figures, and
                // they are honestly marked partial.
                return try await fallback.pinnableSize(root: root)
            }
        }
    }

    /// The shipping transport. Device work: `getService(named:for:)` needs a registered domain and
    /// both extensions installed from a signed build.
    public struct FileProviderPinPreflightTransport: PinPreflightTransporting, @unchecked Sendable {
        private let domain: NSFileProviderDomain
        private let domainIdentifier: String

        public init(domain: NSFileProviderDomain, domainIdentifier: String) {
            self.domain = domain
            self.domainIdentifier = domainIdentifier
        }

        public func pinnableSize(root: String) async throws -> PinnableSizeResult {
            guard let manager = NSFileProviderManager(for: domain),
                let identifier = DriveItemIdentifier(
                    domainIdentifier: domainIdentifier,
                    driveId: nil,
                    fileId: root
                )
            else {
                throw NSError(
                    domain: NSFileProviderErrorDomain,
                    code: NSFileProviderError.providerNotFound.rawValue
                )
            }
            let service: NSFileProviderService = try await withCheckedThrowingContinuation {
                continuation in
                manager.getService(
                    named: ScrimPinPreflight.serviceName,
                    for: NSFileProviderItemIdentifier(identifier.rawValue)
                ) { service, error in
                    if let service {
                        continuation.resume(returning: service)
                    } else {
                        continuation.resume(
                            throwing: error
                                ?? NSError(
                                    domain: NSFileProviderErrorDomain,
                                    code: NSFileProviderError.serverUnreachable.rawValue
                                )
                        )
                    }
                }
            }
            let connection = try await service.fileProviderConnection()
            connection.remoteObjectInterface = NSXPCInterface(
                with: ScrimPinPreflightServicing.self
            )
            connection.resume()
            defer { connection.invalidate() }
            return try await withCheckedThrowingContinuation { continuation in
                let proxy = connection.remoteObjectProxyWithErrorHandler { error in
                    continuation.resume(throwing: error)
                } as? ScrimPinPreflightServicing
                guard let proxy else {
                    continuation.resume(
                        throwing: NSError(
                            domain: NSFileProviderErrorDomain,
                            code: NSFileProviderError.serverUnreachable.rawValue
                        )
                    )
                    return
                }
                proxy.pinnableSize(forFileId: root) { bytes, items, docs, isExact in
                    continuation.resume(
                        returning: PinnableSizeResult(
                            byteCount: bytes,
                            itemCount: items,
                            workspaceDocCount: docs,
                            isExact: isExact
                        )
                    )
                }
            }
        }
    }

    /// The extension's half: one service source, vending the engine's own `pinnableSize`.
    ///
    /// The listener is retained by this object because an `NSXPCListener` that goes out of scope
    /// takes the endpoint with it, and the failure is a connection that simply never arrives.
    public final class PinPreflightServiceSource: NSObject, NSFileProviderServiceSource,
        NSXPCListenerDelegate, ScrimPinPreflightServicing
    {
        private let sizing: PinnableSizing
        private var listeners: [NSXPCListener] = []
        private let lock = NSLock()

        public init(sizing: PinnableSizing) {
            self.sizing = sizing
            super.init()
        }

        public var serviceName: NSFileProviderServiceName { ScrimPinPreflight.serviceName }

        public func makeListenerEndpoint() throws -> NSXPCListenerEndpoint {
            let listener = NSXPCListener.anonymous()
            listener.delegate = self
            listener.resume()
            lock.lock()
            listeners.append(listener)
            lock.unlock()
            return listener.endpoint
        }

        public func listener(
            _ listener: NSXPCListener,
            shouldAcceptNewConnection connection: NSXPCConnection
        ) -> Bool {
            connection.exportedInterface = NSXPCInterface(with: ScrimPinPreflightServicing.self)
            connection.exportedObject = self
            connection.resume()
            return true
        }

        public func pinnableSize(
            forFileId fileId: String,
            reply: @escaping (Int64, Int, Int, Bool) -> Void
        ) {
            let sizing = self.sizing
            Task {
                do {
                    let result = try await sizing.pinnableSize(root: fileId)
                    reply(
                        result.byteCount,
                        result.itemCount,
                        result.workspaceDocCount,
                        result.isExact
                    )
                } catch {
                    // A floor of nothing, marked partial. The caller's own fallback then applies,
                    // and no figure is invented on either side.
                    reply(0, 0, 0, false)
                }
            }
        }
    }
#endif
