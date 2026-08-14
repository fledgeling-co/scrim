#if SCRIM_PIN_SPIKE

    import CryptoKit
    import Foundation

    /// R3 — the committed record of what the corpus *is*, recorded independently of the code under
    /// test, and **the only source of *B* anywhere in this harness**.
    ///
    /// The defect this type exists to make unrepresentable is the one an out-of-family review found
    /// in AC6: a validity gate that computes its floor as `itemsSeen × 200` is the run marking its
    /// own homework, and it passes cleanly on a tree the run never touched. So there is no
    /// memberwise initialiser — `init(from:)` is the only way to make one, the values come from a
    /// file `ScrimPinCorpus` wrote from Drive's own create responses, and `SpikeRunValidity` accepts
    /// a `SpikeCorpusManifest` rather than an `Int` so no caller can pass a number it produced.
    ///
    /// `sourceDigest` is set by `load(contentsOf:)` over the file's bytes and is carried into every
    /// run record, because a run that cites a manifest is only comparable to another run if both
    /// cited the same one.
    public struct SpikeCorpusManifest: Sendable, Equatable, Decodable {
        /// Schema version of the manifest file itself.
        public let schemaVersion: Int
        /// The Drive identifier of the tree's root folder — the pin root every run acts on.
        public let rootIdentifier: String
        /// Every blob (non-folder, materializable) identifier in the tree. `B` is this count.
        public let blobIdentifiers: Set<String>
        /// Every folder identifier, root included. The skeleton assertion counts against this.
        public let folderIdentifiers: Set<String>
        /// Workspace-native rows (R10) — present in the tree, never materializable, counted
        /// separately so they are a skip rather than a failure and never inflate `B`.
        public let workspaceNativeIdentifiers: Set<String>
        /// Byte size per blob identifier. AC9's pin-set total is summed from here, not walked.
        public let byteSizes: [String: Int64]
        /// Parent identifier per item, root excluded. Depth is derived from it.
        public let parents: [String: String]
        /// Deepest path length from the root, asserted ≥ 8 by AC1.
        public let maximumDepth: Int

        /// SHA-256 of the manifest file's bytes, set at load. Empty when the value was decoded from
        /// something other than `load(contentsOf:)`.
        public private(set) var sourceDigest: String = ""

        /// *B*. The blob count and nothing else — folders cost enumeration, not download, which is
        /// why the AC6 floor is stated per blob.
        public var blobCount: Int { blobIdentifiers.count }
        public var folderCount: Int { folderIdentifiers.count }
        public var totalBlobBytes: Int64 { byteSizes.values.reduce(0, +) }

        private enum CodingKeys: String, CodingKey {
            case schemaVersion
            case rootIdentifier
            case blobIdentifiers
            case folderIdentifiers
            case workspaceNativeIdentifiers
            case byteSizes
            case parents
            case maximumDepth
        }

        public enum ManifestError: Error, Equatable, CustomStringConvertible {
            case unsupportedSchemaVersion(Int)
            case rootIsNotAFolder(String)
            case blobAndFolderOverlap([String])
            case workspaceNativeCountedAsBlob([String])
            case missingByteSize([String])
            case depthDisagreesWithParents(recorded: Int, derived: Int)

            public var description: String {
                switch self {
                case .unsupportedSchemaVersion(let version):
                    return "manifest schemaVersion \(version) is not supported"
                case .rootIsNotAFolder(let identifier):
                    return "manifest rootIdentifier \(identifier) is not in folderIdentifiers"
                case .blobAndFolderOverlap(let identifiers):
                    return "identifiers appear as both blob and folder: \(identifiers.sorted())"
                case .workspaceNativeCountedAsBlob(let identifiers):
                    return
                        "Workspace-native identifiers also counted in B, which would put "
                        + "unmaterializable rows behind the AC6 floor: \(identifiers.sorted())"
                case .missingByteSize(let identifiers):
                    return "blobs with no recorded byte size: \(identifiers.sorted())"
                case .depthDisagreesWithParents(let recorded, let derived):
                    return
                        "manifest maximumDepth \(recorded) but the parent map yields \(derived)"
                }
            }
        }

        public static let supportedSchemaVersion = 1

        /// The only initialiser. Decoding is the sole route in, so nothing downstream can mint a
        /// manifest from a figure a run computed.
        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
            guard schemaVersion == Self.supportedSchemaVersion else {
                throw ManifestError.unsupportedSchemaVersion(schemaVersion)
            }
            rootIdentifier = try container.decode(String.self, forKey: .rootIdentifier)
            blobIdentifiers = try container.decode(Set<String>.self, forKey: .blobIdentifiers)
            folderIdentifiers = try container.decode(Set<String>.self, forKey: .folderIdentifiers)
            workspaceNativeIdentifiers =
                try container.decodeIfPresent(
                    Set<String>.self,
                    forKey: .workspaceNativeIdentifiers
                ) ?? []
            byteSizes = try container.decode([String: Int64].self, forKey: .byteSizes)
            parents = try container.decode([String: String].self, forKey: .parents)
            maximumDepth = try container.decode(Int.self, forKey: .maximumDepth)

            try validate()
        }

        /// Internal consistency, checked at decode so a malformed manifest fails at load rather
        /// than producing a plausible-looking floor hours into a run.
        private func validate() throws {
            guard folderIdentifiers.contains(rootIdentifier) else {
                throw ManifestError.rootIsNotAFolder(rootIdentifier)
            }
            let overlap = blobIdentifiers.intersection(folderIdentifiers)
            guard overlap.isEmpty else {
                throw ManifestError.blobAndFolderOverlap(Array(overlap))
            }
            // R10 — a Workspace-native row is never materializable, so counting one in *B* would
            // put a row behind the AC6 floor that no arm can ever clear, and every completed run
            // would read as invalid.
            let miscounted = blobIdentifiers.intersection(workspaceNativeIdentifiers)
            guard miscounted.isEmpty else {
                throw ManifestError.workspaceNativeCountedAsBlob(Array(miscounted))
            }
            let unsized = blobIdentifiers.filter { byteSizes[$0] == nil }
            guard unsized.isEmpty else {
                throw ManifestError.missingByteSize(Array(unsized))
            }
            let derived = Self.deriveMaximumDepth(parents: parents, root: rootIdentifier)
            guard derived == maximumDepth else {
                throw ManifestError.depthDisagreesWithParents(
                    recorded: maximumDepth,
                    derived: derived
                )
            }
        }

        /// Longest chain from the root, counted in edges. The root sits at depth 0.
        static func deriveMaximumDepth(parents: [String: String], root: String) -> Int {
            var memo: [String: Int] = [root: 0]

            func depth(of identifier: String) -> Int {
                if let cached = memo[identifier] { return cached }
                // Walk to a known ancestor, then unwind — an explicit stack rather than recursion so
                // an 8-deep tree and an 800-deep one cost the same stack.
                var chain: [String] = []
                var cursor = identifier
                var base = 0
                while memo[cursor] == nil {
                    chain.append(cursor)
                    guard let parent = parents[cursor] else {
                        // An item with no recorded parent is treated as its own root at depth 0;
                        // a disconnected corpus shows up as a short depth, which AC1 rejects.
                        base = 0
                        break
                    }
                    cursor = parent
                }
                base = memo[cursor] ?? 0
                for item in chain.reversed() {
                    base += 1
                    memo[item] = base
                }
                return memo[identifier] ?? 0
            }

            var maximum = 0
            for identifier in parents.keys {
                maximum = max(maximum, depth(of: identifier))
            }
            return maximum
        }

        /// Reads the committed file, records its digest, and decodes. The digest is over the bytes
        /// on disk so a record can name exactly which manifest it was measured against.
        public static func load(contentsOf url: URL) throws -> SpikeCorpusManifest {
            let data = try Data(contentsOf: url, options: [.mappedIfSafe])
            return try load(data: data)
        }

        /// Split out so a test can drive the same path without a file. The digest is still over the
        /// bytes decoded, which is the property a run record cites.
        public static func load(data: Data) throws -> SpikeCorpusManifest {
            var manifest = try JSONDecoder().decode(SpikeCorpusManifest.self, from: data)
            manifest.sourceDigest = SHA256.hash(data: data)
                .map { String(format: "%02x", $0) }
                .joined()
            return manifest
        }

        /// AC1 — the corpus floors, asserted before any run and against this record rather than
        /// against a run's own enumeration.
        public struct CorpusFloors: Sendable, Equatable {
            public var minimumBlobCount: Int
            public var minimumDepth: Int
            public init(minimumBlobCount: Int = 10_000, minimumDepth: Int = 8) {
                self.minimumBlobCount = minimumBlobCount
                self.minimumDepth = minimumDepth
            }
        }

        public enum FloorFailure: Equatable, Sendable, CustomStringConvertible {
            case blobCountBelowFloor(observed: Int, floor: Int)
            case depthBelowFloor(observed: Int, floor: Int)

            public var description: String {
                switch self {
                case .blobCountBelowFloor(let observed, let floor):
                    return "manifest blob count \(observed) is below the AC1 floor of \(floor)"
                case .depthBelowFloor(let observed, let floor):
                    return "manifest maximum depth \(observed) is below the AC1 floor of \(floor)"
                }
            }
        }

        public func floorFailures(against floors: CorpusFloors = CorpusFloors()) -> [FloorFailure] {
            var failures: [FloorFailure] = []
            if blobCount < floors.minimumBlobCount {
                failures.append(
                    .blobCountBelowFloor(observed: blobCount, floor: floors.minimumBlobCount)
                )
            }
            if maximumDepth < floors.minimumDepth {
                failures.append(
                    .depthBelowFloor(observed: maximumDepth, floor: floors.minimumDepth)
                )
            }
            return failures
        }
    }

#endif
