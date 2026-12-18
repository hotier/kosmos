import Foundation

enum LedgerPersistencePolicy {
    static func hasExternalChange(
        persistedGeneration: Int,
        persistedFingerprint: UInt64?,
        diskGeneration: Int,
        diskFingerprint: UInt64
    ) -> Bool {
        persistedGeneration != diskGeneration || persistedFingerprint != diskFingerprint
    }

    static func canWriteMissingArchive(
        persistedGeneration: Int,
        persistedFingerprint: UInt64?
    ) -> Bool {
        persistedGeneration == 0 && persistedFingerprint == nil
    }

    static func nextGeneration(
        persistedGeneration: Int,
        diskGeneration: Int
    ) -> Int {
        max(persistedGeneration, diskGeneration) + 1
    }
}
