import Foundation

enum LedgerPersistenceSelfTest {
    struct Result: CustomStringConvertible {
        var passed = 0
        var failed = 0
        var details: [String] = []

        var succeeded: Bool { failed == 0 }

        var description: String {
            "Ledger persistence self-test: \(passed) passed, \(failed) failed"
                + (details.isEmpty ? "" : "\n" + details.joined(separator: "\n"))
        }
    }

    static func run() -> Result {
        var result = Result()
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("moneynote-ledger-persistence-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        checkMissingArchive(in: directory, result: &result)
        checkRoundTrip(in: directory, result: &result)
        checkCorruptAndEmptyArchives(in: directory, result: &result)
        checkUnreadableArchive(in: directory, result: &result)
        checkQuarantineNeverOverwrites(in: directory, result: &result)
        checkPersistencePolicy(result: &result)
        return result
    }

    private static func checkMissingArchive(in directory: URL, result: inout Result) {
        let archive = LedgerDiskArchive(fileURL: directory.appendingPathComponent("missing.json"))
        if case .missing = archive.read() {
            pass(&result, true, "missing archive is distinguished from corruption")
        } else {
            pass(&result, false, "missing archive is distinguished from corruption")
        }
    }

    private static func checkRoundTrip(in directory: URL, result: inout Result) {
        let url = directory.appendingPathComponent("roundtrip.json")
        let archive = LedgerDiskArchive(fileURL: url)
        let snapshot = makeSnapshot(generation: 7, revision: 11)
        do {
            let encoded = try archive.encode(snapshot)
            try archive.write(encoded.data)
            switch archive.read() {
            case .loaded(let decoded, let fingerprint):
                pass(&result, decoded.generation == 7, "round-trip preserves generation")
                pass(&result, decoded.revision == 11, "round-trip preserves revision")
                pass(
                    &result,
                    decoded.settings.currentBookId == snapshot.settings.currentBookId,
                    "round-trip preserves settings"
                )
                pass(&result, fingerprint == encoded.fingerprint, "round-trip reuses content fingerprint")
            default:
                fail(&result, "round-trip archive loads as valid")
            }
        } catch {
            fail(&result, "round-trip test threw: \(error)")
        }
    }

    private static func checkCorruptAndEmptyArchives(in directory: URL, result: inout Result) {
        let corruptURL = directory.appendingPathComponent("corrupt.json")
        let corruptBytes = Data("{\"transactions\":".utf8)
        do {
            try corruptBytes.write(to: corruptURL)
            let corrupt = LedgerDiskArchive(fileURL: corruptURL)
            if case .corrupt = corrupt.read() {
                pass(&result, true, "malformed JSON is reported as corruption")
            } else {
                fail(&result, "malformed JSON is reported as corruption")
            }
            pass(
                &result,
                try Data(contentsOf: corruptURL) == corruptBytes,
                "reading corruption never alters the original archive"
            )

            let emptyURL = directory.appendingPathComponent("empty.json")
            try Data().write(to: emptyURL)
            if case .corrupt = LedgerDiskArchive(fileURL: emptyURL).read() {
                pass(&result, true, "empty archive is reported as corruption")
            } else {
                fail(&result, "empty archive is reported as corruption")
            }
        } catch {
            fail(&result, "corrupt/empty test threw: \(error)")
        }
    }

    private static func checkUnreadableArchive(in directory: URL, result: inout Result) {
        let url = directory.appendingPathComponent("unreadable.json")
        do {
            try Data("{}".utf8).write(to: url)
            try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: url.path)
            defer {
                _ = try? FileManager.default.setAttributes(
                    [.posixPermissions: 0o600],
                    ofItemAtPath: url.path
                )
            }
            switch LedgerDiskArchive(fileURL: url).read() {
            case .unreadable:
                pass(&result, true, "I/O failure is distinguished from missing/corrupt")
            default:
                fail(&result, "I/O failure is distinguished from missing/corrupt")
            }
        } catch {
            fail(&result, "unreadable test threw: \(error)")
        }
    }

    private static func checkQuarantineNeverOverwrites(
        in directory: URL,
        result: inout Result
    ) {
        let originalURL = directory.appendingPathComponent("moneynote.json")
        let archive = LedgerDiskArchive(fileURL: originalURL)
        let first = Data("first-corrupt".utf8)
        let second = Data("second-corrupt".utf8)
        do {
            try first.write(to: originalURL)
            let firstBackup = try archive.quarantineInvalidArchive()
            try second.write(to: originalURL)
            let secondBackup = try archive.quarantineInvalidArchive()

            guard let firstBackup, let secondBackup else {
                fail(&result, "quarantine returns backup URLs")
                return
            }
            pass(&result, firstBackup != secondBackup, "quarantine creates unique backup names")
            pass(
                &result,
                try Data(contentsOf: firstBackup) == first,
                "first quarantined archive is preserved"
            )
            pass(
                &result,
                try Data(contentsOf: secondBackup) == second,
                "second quarantined archive is preserved"
            )
            pass(
                &result,
                !FileManager.default.fileExists(atPath: originalURL.path),
                "quarantine moves rather than copies the invalid active archive"
            )
        } catch {
            fail(&result, "quarantine test threw: \(error)")
        }
    }

    private static func checkPersistencePolicy(result: inout Result) {
        pass(
            &result,
            !LedgerPersistencePolicy.hasExternalChange(
                persistedGeneration: 3,
                persistedFingerprint: 42,
                diskGeneration: 3,
                diskFingerprint: 42
            ),
            "same generation and bytes are not an external change"
        )
        pass(
            &result,
            LedgerPersistencePolicy.hasExternalChange(
                persistedGeneration: 3,
                persistedFingerprint: 42,
                diskGeneration: 3,
                diskFingerprint: 43
            ),
            "changed bytes are detected even with the same generation"
        )
        pass(
            &result,
            LedgerPersistencePolicy.hasExternalChange(
                persistedGeneration: 3,
                persistedFingerprint: 42,
                diskGeneration: 4,
                diskFingerprint: 42
            ),
            "changed generation is detected even if a fingerprint collides"
        )
        pass(
            &result,
            LedgerPersistencePolicy.hasExternalChange(
                persistedGeneration: 0,
                persistedFingerprint: nil,
                diskGeneration: 0,
                diskFingerprint: 1
            ),
            "an archive created externally after an empty startup is detected"
        )
        pass(
            &result,
            LedgerPersistencePolicy.canWriteMissingArchive(
                persistedGeneration: 0,
                persistedFingerprint: nil
            ),
            "fresh startup may create a missing archive"
        )
        pass(
            &result,
            !LedgerPersistencePolicy.canWriteMissingArchive(
                persistedGeneration: 2,
                persistedFingerprint: 99
            ),
            "previously persisted archive disappearance blocks overwrite"
        )
        pass(
            &result,
            LedgerPersistencePolicy.nextGeneration(
                persistedGeneration: 5,
                diskGeneration: 3
            ) == 6,
            "next generation advances above both local and disk state"
        )
    }

    private static func makeSnapshot(generation: Int, revision: Int) -> LedgerSnapshot {
        LedgerSnapshot(
            transactions: [],
            categories: Category.defaults,
            accounts: Account.defaults,
            books: Book.defaults,
            budgets: [],
            recurringRules: [],
            savingsGoals: [],
            settings: AppSettings(),
            revision: revision,
            generation: generation
        )
    }

    private static func pass(_ result: inout Result, _ condition: Bool, _ name: String) {
        if condition {
            result.passed += 1
        } else {
            fail(&result, name)
        }
    }

    private static func fail(_ result: inout Result, _ name: String) {
        result.failed += 1
        result.details.append("FAIL: \(name)")
    }
}
