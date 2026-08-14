#if canImport(FileProvider)
    import FileProvider
    import Foundation

    /// Clause 12's disposition for a `.contents` write that reached the extension anyway.
    ///
    /// **This file exists on its own because it is the one that deletes a user's Google Doc if it
    /// grows an error return.** The framework has no "write not allowed" terminal error in the
    /// `modifyItem` taxonomy, so the refusal has to be spelled as a success — and every
    /// affirmative-looking alternative is destructive:
    ///
    /// - `NSFileProviderError.excludedFromSync` — verbatim: *"The system will ensure that the item
    ///   (and any descendents …) are downloaded, and then issue a `deleteItem` call"*. That
    ///   deletes the document from Drive.
    /// - `notAuthenticated` is `-1000`, *"The user credentials cannot be verified"*. The system
    ///   presents it and **backs the whole domain off until it is next signalled**, and
    ///   FileProviderUI reads the same code as its cue to show a sign-in sheet — so one TextEdit
    ///   save on a Google Doc would tell a signed-in user they are signed out and stall every
    ///   other modification in the domain.
    /// - `cannotSynchronize` marks the item permanently broken until the next disk change.
    ///
    /// What is left is the header's own mechanism for *"what is on disk is not what I have"*:
    /// complete **successfully** with the current item, `stillPendingFields` empty, and
    /// `shouldFetchContent == YES`. The `fetchContents` that follows is clause 9, and it restores
    /// the stub over the edit.
    public enum WorkspaceWriteRejection {
        /// The whole disposition, as a value, so it can be table-tested rather than inferred from
        /// a control-flow graph.
        public struct Disposition: Sendable, Equatable {
            /// Always empty. A non-empty set tells the system this extension will report those
            /// fields later, and nothing here ever will.
            public let stillPendingFields: NSFileProviderItemFields
            /// Clause 12's restore.
            public let shouldFetchContent: Bool
            /// Clause 12 — "issues no Drive request". Carried as data so a test can assert the
            /// decision, not only observe the absence of a call.
            public let issuesDriveRequest: Bool
            /// Clause 12 — no conflict copy. Workspace-native items never enter SCR-0017's path.
            public let createsConflictCopy: Bool
            /// There is no error on any path out of this type. The property is here so the
            /// exhaustive test can assert it rather than trust the absence of a case.
            public let error: NSError?

            public init(
                stillPendingFields: NSFileProviderItemFields,
                shouldFetchContent: Bool,
                issuesDriveRequest: Bool,
                createsConflictCopy: Bool,
                error: NSError?
            ) {
                self.stillPendingFields = stillPendingFields
                self.shouldFetchContent = shouldFetchContent
                self.issuesDriveRequest = issuesDriveRequest
                self.createsConflictCopy = createsConflictCopy
                self.error = error
            }
        }

        /// True when the modification the system is reporting touches the stub's bytes.
        ///
        /// `.contents` only. A rename arrives as `.filename`, a move as `.parentItemIdentifier`,
        /// and both are ordinary SCR-0007 modifications on a Workspace item — the capabilities in
        /// `WorkspaceItemShape` allow them on purpose.
        public static func isContentWrite(_ changedFields: NSFileProviderItemFields) -> Bool {
            changedFields.contains(.contents)
        }

        /// Clause 12's answer. The success that restores the stub.
        public static let restoreStub = Disposition(
            stillPendingFields: [],
            shouldFetchContent: true,
            issuesDriveRequest: false,
            createsConflictCopy: false,
            error: nil
        )

        /// The disposition for a modification that is **not** a content write: nothing here
        /// applies and the caller carries on down SCR-0007's ordinary path.
        public static func disposition(
            for changedFields: NSFileProviderItemFields
        ) -> Disposition? {
            isContentWrite(changedFields) ? restoreStub : nil
        }
    }
#endif
