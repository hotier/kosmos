import Foundation

@MainActor
enum PersistenceSelfTest {
    struct Result: CustomStringConvertible {
        var passed = 0
        var failed = 0
        var details: [String] = []

        var succeeded: Bool { failed == 0 }

        var description: String {
            "Persistence self-test: \(passed) passed, \(failed) failed"
                + (details.isEmpty ? "" : "\n" + details.joined(separator: "\n"))
        }
    }

    static func run() async -> Result {
        var result = Result()
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("moneynote-persistence-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        checkCorruptJournalIsolation(in: directory, result: &result)
        checkPartialCorruptionIsNotDropped(in: directory, result: &result)
        checkQuarantineNeverOverwrites(in: directory, result: &result)
        checkReadFailureDoesNotOverwrite(in: directory, result: &result)
        checkQuarantineFailureBlocksWrites(in: directory, result: &result)
        checkInitAcquiresFileLock(in: directory, result: &result)
        checkConcurrentUpdates(in: directory, result: &result)
        checkArchiveKeepsActiveLogBounded(in: directory, result: &result)
        checkLegacyArchiveMigration(in: directory, result: &result)
        checkCorruptArchiveIsNotOverwritten(in: directory, result: &result)
        await checkArchivedCommitterLookups(in: directory, result: &result)
        await checkArchivedFailedRetryAndRetirement(in: directory, result: &result)
        return result
    }

    private static func checkCorruptJournalIsolation(
        in directory: URL,
        result: inout Result
    ) {
        let journalURL = directory.appendingPathComponent("corrupt-journal.json")
        do {
            try Data("{not-json".utf8).write(to: journalURL)
            let journal = EntryJournalStore(fileURL: journalURL)
            pass(&result, journal.snapshot().isEmpty, "corrupt journal loads as empty")
            let backups = try FileManager.default.contentsOfDirectory(atPath: directory.path)
                .filter { $0.contains("corrupt-journal.corrupt-") && $0.hasSuffix(".json") }
            pass(&result, backups.count == 1, "corrupt journal is quarantined to a backup file")
            pass(
                &result,
                !FileManager.default.fileExists(atPath: journalURL.path),
                "corrupt active journal is moved before a fresh write"
            )
            try journal.update { records in
                records.append(makeRecord(id: "after-corruption", updatedAt: Date()))
            }
            pass(
                &result,
                EntryJournalStore(fileURL: journalURL).snapshot().count == 1,
                "fresh journal remains writable after quarantine"
            )
        } catch {
            fail(&result, "corrupt journal test threw: \(error)")
        }
    }

    private static func checkPartialCorruptionIsNotDropped(
        in directory: URL,
        result: inout Result
    ) {
        let valid = makeRecord(
            id: "valid-partial",
            updatedAt: Date(timeIntervalSince1970: 1_800_000_000)
        )

        do {
            let structurallyInvalid = makeRecord(
                id: "partial-invalid",
                updatedAt: Date(timeIntervalSince1970: 1_800_000_001)
            )
            var recordObjects = try encodedRecordObjects([valid, structurallyInvalid])
            var invalid = recordObjects[1]
            invalid["commitID"] = "   "
            recordObjects[1] = invalid
            let invalidRecordData = try encodeDocument(recordObjects: recordObjects)
            try assertDocumentIsQuarantined(
                invalidRecordData,
                name: "partial-invalid-record-journal",
                directory: directory,
                result: &result
            )

            let semanticallyInvalid = makeRecord(
                id: "semantic-invalid",
                updatedAt: Date(timeIntervalSince1970: 1_800_000_002)
            )
            var invalidAmountObjects = try encodedRecordObjects([valid, semanticallyInvalid])
            var invalidAmount = invalidAmountObjects[1]
            var entry = invalidAmount["entry"] as? [String: Any] ?? [:]
            entry["amountCents"] = 0
            invalidAmount["entry"] = entry
            invalidAmountObjects[1] = invalidAmount
            let invalidAmountData = try encodeDocument(recordObjects: invalidAmountObjects)
            try assertDocumentIsQuarantined(
                invalidAmountData,
                name: "semantic-invalid-record-journal",
                directory: directory,
                result: &result
            )

            try assertDocumentIsQuarantined(
                Data("{\"records\":[{\"bad\":true}]}".utf8),
                name: "lossy-document-journal",
                directory: directory,
                result: &result
            )
        } catch {
            fail(&result, "partial corruption test threw: \(error)")
        }
    }

    private static func assertDocumentIsQuarantined(
        _ data: Data,
        name: String,
        directory: URL,
        result: inout Result
    ) throws {
        let journalURL = directory.appendingPathComponent("\(name).json")
        try data.write(to: journalURL)
        let journal = EntryJournalStore(fileURL: journalURL)
        pass(&result, journal.snapshot().isEmpty, "\(name) is not silently partially loaded")
        let backupURL = try singleQuarantineBackup(named: name, in: directory)
        pass(
            &result,
            try Data(contentsOf: backupURL) == data,
            "\(name) quarantines the complete original bytes"
        )
        pass(
            &result,
            !FileManager.default.fileExists(atPath: journalURL.path),
            "\(name) removes the invalid active journal"
        )
    }

    private static func checkQuarantineNeverOverwrites(
        in directory: URL,
        result: inout Result
    ) {
        let base = "preserve-journal"
        let journalURL = directory.appendingPathComponent("\(base).json")
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let now = Date()
        let sentinelNames = (-2...2).map { offset in
            "\(base).corrupt-\(formatter.string(from: now.addingTimeInterval(Double(offset)))).json"
        }
        do {
            for (index, name) in sentinelNames.enumerated() {
                try Data("sentinel-\(index)".utf8).write(
                    to: directory.appendingPathComponent(name)
                )
            }
            let first = Data("first-corrupt-bytes".utf8)
            let second = Data("second-corrupt-bytes".utf8)
            try first.write(to: journalURL)
            _ = EntryJournalStore(fileURL: journalURL)
            try second.write(to: journalURL)
            _ = EntryJournalStore(fileURL: journalURL)

            let sentinelsIntact = try sentinelNames.enumerated().allSatisfy { index, name in
                let url = directory.appendingPathComponent(name)
                return try Data(contentsOf: url) == Data("sentinel-\(index)".utf8)
            }
            pass(
                &result,
                sentinelsIntact,
                "quarantine never deletes existing same-second backups"
            )

            let backups = try FileManager.default.contentsOfDirectory(atPath: directory.path)
                .filter { $0.hasPrefix("\(base).corrupt-") && $0.hasSuffix(".json") }
                .map { directory.appendingPathComponent($0) }
                .filter { !sentinelNames.contains($0.lastPathComponent) }
            let contents = try backups.map { try Data(contentsOf: $0) }
            pass(
                &result,
                backups.count >= 2
                    && contents.contains(first)
                    && contents.contains(second),
                "repeated corrupt journals produce distinct backups"
            )
        } catch {
            fail(&result, "quarantine preservation test threw: \(error)")
        }
    }

    private static func checkReadFailureDoesNotOverwrite(
        in directory: URL,
        result: inout Result
    ) {
        let journalURL = directory.appendingPathComponent("unreadable-journal.json")
        do {
            try FileManager.default.createDirectory(at: journalURL, withIntermediateDirectories: true)
            let markerURL = journalURL.appendingPathComponent("marker.txt")
            let marker = Data("keep-me".utf8)
            try marker.write(to: markerURL)

            let journal = EntryJournalStore(fileURL: journalURL)
            pass(&result, journal.snapshot().isEmpty, "unreadable journal does not fabricate records")
            do {
                try journal.update { records in
                    records.append(makeRecord(id: "must-not-write", updatedAt: Date()))
                }
                fail(&result, "unreadable journal update must fail")
            } catch EntryJournalStoreError.journalUnreadable(_, _) {
                pass(&result, true, "unreadable journal is distinguished from a missing file")
            } catch {
                fail(&result, "unexpected unreadable journal error: \(error)")
            }
            pass(
                &result,
                try Data(contentsOf: markerURL) == marker,
                "unreadable journal path is never replaced"
            )
            let backups = try FileManager.default.contentsOfDirectory(atPath: directory.path)
                .filter { $0.contains("unreadable-journal.corrupt-") }
            pass(&result, backups.isEmpty, "read failures are not quarantined as corruption")
        } catch {
            fail(&result, "read failure test threw: \(error)")
        }
    }

    private static func checkQuarantineFailureBlocksWrites(
        in directory: URL,
        result: inout Result
    ) {
        let overlongName = String(repeating: "x", count: 235) + ".json"
        let journalURL = directory.appendingPathComponent(overlongName)
        let corruptBytes = Data("{broken-quarantine".utf8)
        do {
            try corruptBytes.write(to: journalURL)
            let journal = EntryJournalStore(fileURL: journalURL)
            pass(
                &result,
                journal.snapshot().isEmpty,
                "failed quarantine does not invent loaded records"
            )
            do {
                try journal.update { records in
                    records.append(makeRecord(id: "blocked-by-quarantine", updatedAt: Date()))
                }
                fail(&result, "update must not overwrite a journal whose quarantine failed")
            } catch EntryJournalStoreError.quarantineFailed(_, _) {
                pass(&result, true, "quarantine failure is propagated to journal writes")
            } catch {
                fail(&result, "unexpected quarantine failure error: \(error)")
            }
            pass(
                &result,
                try Data(contentsOf: journalURL) == corruptBytes,
                "original corrupt bytes survive a failed quarantine attempt"
            )
        } catch {
            fail(&result, "quarantine failure test threw: \(error)")
        }
    }

    private static func checkInitAcquiresFileLock(
        in directory: URL,
        result: inout Result
    ) {
        let journalURL = directory.appendingPathComponent("locked-init-journal.json")
        let blocker = CrossProcessFileLock(protectedFileURL: journalURL)
        let holderStarted = DispatchSemaphore(value: 0)
        let releaseHolder = DispatchSemaphore(value: 0)
        let holderFinished = DispatchSemaphore(value: 0)

        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try blocker.withLock {
                    holderStarted.signal()
                    _ = releaseHolder.wait(timeout: .now() + 5)
                }
            } catch {
                holderStarted.signal()
            }
            holderFinished.signal()
        }

        guard holderStarted.wait(timeout: .now() + 2) == .success else {
            fail(&result, "could not acquire test file lock")
            return
        }

        let initFinished = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            _ = EntryJournalStore(fileURL: journalURL)
            initFinished.signal()
        }
        let beforeRelease = initFinished.wait(timeout: .now() + 0.25)
        releaseHolder.signal()
        var afterRelease = beforeRelease
        if beforeRelease == .timedOut {
            afterRelease = initFinished.wait(timeout: .now() + 3)
        }
        _ = holderFinished.wait(timeout: .now() + 3)
        pass(
            &result,
            beforeRelease == .timedOut && afterRelease == .success,
            "journal initialization loads under the cross-process file lock"
        )
    }

    private static func checkConcurrentUpdates(
        in directory: URL,
        result: inout Result
    ) {
        let journalURL = directory.appendingPathComponent("concurrent-journal.json")
        let firstStore = EntryJournalStore(fileURL: journalURL)
        let secondStore = EntryJournalStore(fileURL: journalURL)
        let group = DispatchGroup()
        let now = Date()

        for (index, journal) in [firstStore, secondStore].enumerated() {
            let record = makeRecord(id: "concurrent-\(index)", updatedAt: now)
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                defer { group.leave() }
                do {
                    try journal.update { records in
                        Thread.sleep(forTimeInterval: 0.15)
                        records.append(record)
                    }
                } catch {
                    // The assertion below reports the missing record.
                }
            }
        }
        group.wait()

        let records = EntryJournalStore(fileURL: journalURL).snapshot()
        let ids = Set(records.map(\.commitID))
        pass(
            &result,
            records.count == 2 && ids == ["commit-concurrent-0", "commit-concurrent-1"],
            "file lock preserves both overlapping journal updates"
        )
    }

    private static func checkArchiveKeepsActiveLogBounded(
        in directory: URL,
        result: inout Result
    ) {
        let journalURL = directory.appendingPathComponent("archive-journal.json")
        let legacyArchiveURL = archiveURL(for: journalURL)
        let archiveDirectoryURL = archiveStoreURL(for: journalURL)
        let journal = EntryJournalStore(fileURL: journalURL)
        let baseDate = Date(timeIntervalSince1970: 1_800_000_000)
        do {
            try journal.update { records in
                records.append(contentsOf: (0..<1_005).map { index in
                    makeRecord(
                        id: "archive-\(index)",
                        updatedAt: baseDate.addingTimeInterval(Double(index))
                    )
                })
            }
            let active = EntryJournalStore(fileURL: journalURL).snapshot()
            pass(&result, active.count == 1_000, "active journal stays within its record limit")
            pass(
                &result,
                !active.contains(where: { $0.commitID == "commit-archive-0" }),
                "oldest terminal record leaves the active journal"
            )
            var archivedIDs: [String] = []
            for index in 0..<5 {
                let commitID = "commit-archive-\(index)"
                if try journal.record(forCommitID: commitID) != nil {
                    archivedIDs.append(commitID)
                }
            }
            pass(
                &result,
                archivedIDs == (0..<5).map { "commit-archive-\($0)" },
                "archive keeps the oldest terminal records individually addressable"
            )
            let keyMatches = try journal.records(
                matchingKey: "key-archive-0",
                sourceFingerprint: "source-archive-0"
            )
            pass(
                &result,
                keyMatches.map(\.commitID) == ["commit-archive-0"],
                "archive key and source indexes resolve overflow records"
            )
            pass(
                &result,
                !FileManager.default.fileExists(atPath: legacyArchiveURL.path),
                "new archive does not rewrite a monolithic archive file"
            )
            pass(
                &result,
                FileManager.default.fileExists(atPath: archiveDirectoryURL.path),
                "bounded archive directory is created"
            )
        } catch {
            fail(&result, "archive test threw: \(error)")
        }
    }

    private static func checkLegacyArchiveMigration(
        in directory: URL,
        result: inout Result
    ) {
        let journalURL = directory.appendingPathComponent("legacy-archive-journal.json")
        let legacyArchiveURL = archiveURL(for: journalURL)
        let archiveDirectoryURL = archiveStoreURL(for: journalURL)
        let journal = EntryJournalStore(fileURL: journalURL)
        let baseDate = Date(timeIntervalSince1970: 1_810_000_000)
        let legacyRecord = makeRecord(
            id: "legacy-archive-0",
            updatedAt: baseDate.addingTimeInterval(-100)
        )
        do {
            let legacyBytes = try encodeDocument(records: [legacyRecord])
            try legacyBytes.write(to: legacyArchiveURL)
            try journal.update { records in
                records.append(contentsOf: (0..<1_005).map { index in
                    makeRecord(
                        id: "migrated-\(index)",
                        updatedAt: baseDate.addingTimeInterval(Double(index))
                    )
                })
            }

            pass(
                &result,
                try journal.record(forCommitID: legacyRecord.commitID) == legacyRecord,
                "legacy archive records remain addressable after migration"
            )
            let legacyKeyMatches = try journal.records(
                matchingKey: legacyRecord.idempotencyKey,
                sourceFingerprint: legacyRecord.sourceFingerprint
            )
            pass(
                &result,
                legacyKeyMatches.map(\.commitID) == [legacyRecord.commitID],
                "legacy records are indexed by key and source"
            )
            pass(
                &result,
                !FileManager.default.fileExists(atPath: legacyArchiveURL.path),
                "legacy aggregate archive is retired only after migration"
            )
            let archivedFiles = try allFiles(under: archiveDirectoryURL)
            let legacySources = archivedFiles.filter {
                $0.lastPathComponent.hasPrefix("legacy-source-")
            }
            let preservedLegacyBytes = legacySources.count == 1
                ? try Data(contentsOf: legacySources[0])
                : nil
            pass(
                &result,
                legacySources.count == 1
                    && preservedLegacyBytes == legacyBytes,
                "legacy archive bytes are preserved during migration"
            )
            pass(
                &result,
                try journal.record(forCommitID: "commit-migrated-0") != nil,
                "new overflow records coexist with migrated legacy records"
            )
        } catch {
            fail(&result, "legacy archive migration test threw: \(error)")
        }
    }

    private static func checkCorruptArchiveIsNotOverwritten(
        in directory: URL,
        result: inout Result
    ) {
        let corruptJournalURL = directory.appendingPathComponent("corrupt-archive-journal.json")
        let corruptArchiveURL = archiveURL(for: corruptJournalURL)
        let invalidRecordArchive = Data("{\"schemaVersion\":1,\"records\":[{\"bad\":true}]}".utf8)
        do {
            try invalidRecordArchive.write(to: corruptArchiveURL)
            let journal = EntryJournalStore(fileURL: corruptJournalURL)
            do {
                try journal.update { records in
                    records.append(contentsOf: (0..<1_005).map { index in
                        makeRecord(
                            id: "blocked-\(index)",
                            updatedAt: Date(timeIntervalSince1970: 1_820_000_000 + Double(index))
                        )
                    })
                }
                fail(&result, "update must fail when the existing archive is corrupt")
            } catch EntryJournalStoreError.archiveCorrupt(_, _) {
                pass(&result, true, "invalid legacy archive is reported as corruption")
            } catch {
                fail(&result, "unexpected corrupt archive error: \(error)")
            }
            pass(
                &result,
                try Data(contentsOf: corruptArchiveURL) == invalidRecordArchive,
                "corrupt archive bytes are never overwritten"
            )
            pass(
                &result,
                !FileManager.default.fileExists(atPath: corruptJournalURL.path),
                "failed archive migration does not commit the active journal update"
            )
        } catch {
            fail(&result, "corrupt archive test threw: \(error)")
        }

        let unreadableJournalURL = directory.appendingPathComponent("unreadable-archive-journal.json")
        let unreadableArchiveURL = archiveURL(for: unreadableJournalURL)
        do {
            try FileManager.default.createDirectory(
                at: unreadableArchiveURL,
                withIntermediateDirectories: true
            )
            let markerURL = unreadableArchiveURL.appendingPathComponent("marker.txt")
            try Data("archive-marker".utf8).write(to: markerURL)
            let journal = EntryJournalStore(fileURL: unreadableJournalURL)
            do {
                try journal.update { records in
                    records.append(contentsOf: (0..<1_005).map { index in
                        makeRecord(
                            id: "unreadable-\(index)",
                            updatedAt: Date(timeIntervalSince1970: 1_830_000_000 + Double(index))
                        )
                    })
                }
                fail(&result, "update must fail when the existing archive is unreadable")
            } catch EntryJournalStoreError.archiveUnreadable(_, _) {
                pass(&result, true, "archive read failures are distinguished from absence")
            } catch {
                fail(&result, "unexpected unreadable archive error: \(error)")
            }
            pass(
                &result,
                FileManager.default.fileExists(atPath: markerURL.path),
                "unreadable archive path is preserved"
            )
        } catch {
            fail(&result, "unreadable archive test threw: \(error)")
        }
    }

    private static func checkArchivedCommitterLookups(
        in directory: URL,
        result: inout Result
    ) async {
        let journalURL = directory.appendingPathComponent("committer-archive-journal.json")
        let baseDate = Date(timeIntervalSince1970: 1_840_000_000)
        let request = makeRequest(
            id: "committer-archived-target",
            sourceFingerprint: "source-committer-archived-target",
            createdAt: baseDate
        )
        let target = makeRecord(
            id: "committer-archived-target",
            updatedAt: baseDate,
            status: .committed,
            request: request
        )
        do {
            try seedArchive(
                target: target,
                journalURL: journalURL,
                baseDate: baseDate,
                result: &result
            )
            let journal = EntryJournalStore(fileURL: journalURL)
            let store = Store()
            store.seed([target.expectedTransaction])
            let committer = EntryCommitter(store: store, journalURL: journalURL)

            pass(
                &result,
                committer.activeReceipt(
                    forSourceFingerprint: request.sourceFingerprint ?? ""
                )?.commitID == target.commitID,
                "active receipt lookup finds archived committed records"
            )

            let replay = await committer.commit(request)
            if case .replayed(let receipt) = replay {
                pass(
                    &result,
                    receipt.commitID == target.commitID
                        && store.transactions.count == 1,
                    "archived committed record replays idempotently"
                )
            } else {
                fail(&result, "archived committed record should replay")
            }

            let duplicateRequest = makeRequest(
                id: "committer-archived-duplicate",
                sourceFingerprint: request.sourceFingerprint,
                createdAt: baseDate.addingTimeInterval(1)
            )
            let duplicate = await committer.commit(duplicateRequest)
            if case .conflict(let conflict) = duplicate,
               conflict.reason == .duplicateSourceFingerprint,
               conflict.existingReceipt?.commitID == target.commitID {
                pass(&result, true, "archived source fingerprints still block duplicates")
            } else {
                fail(&result, "archived source fingerprint should block duplicate commit")
            }

            let undo = await committer.undo(commitID: target.commitID)
            if case .undone(let receipt) = undo {
                let archivedStatus = try journal.record(
                    forCommitID: target.commitID
                )?.status
                pass(
                    &result,
                    receipt.commitID == target.commitID
                        && store.transactions.isEmpty
                        && archivedStatus == .undone,
                    "archived committed record remains undoable"
                )
            } else {
                fail(&result, "archived committed record should undo")
            }
            pass(
                &result,
                committer.activeReceipt(
                    forSourceFingerprint: request.sourceFingerprint ?? ""
                ) == nil,
                "undone archived receipt is no longer active"
            )
        } catch {
            fail(&result, "archived committer lookup test threw: \(error)")
        }
    }

    private static func checkArchivedFailedRetryAndRetirement(
        in directory: URL,
        result: inout Result
    ) async {
        let retryURL = directory.appendingPathComponent("committer-retry-journal.json")
        let retryDate = Date(timeIntervalSince1970: 1_850_000_000)
        let retryRequest = makeRequest(
            id: "committer-retry-target",
            sourceFingerprint: "source-committer-retry-target",
            createdAt: retryDate
        )
        let retryTarget = makeRecord(
            id: "committer-retry-target",
            updatedAt: retryDate,
            status: .failed,
            request: retryRequest
        )
        do {
            try seedArchive(
                target: retryTarget,
                journalURL: retryURL,
                baseDate: retryDate,
                result: &result
            )
            let store = Store()
            let committer = EntryCommitter(store: store, journalURL: retryURL)
            let outcome = await committer.commit(retryRequest)
            if case .committed(let receipt) = outcome {
                let active = EntryJournalStore(fileURL: retryURL).snapshot()
                pass(
                    &result,
                    receipt.commitID == retryTarget.commitID
                        && store.transactions.count == 1
                        && active
                            .contains(where: {
                                $0.commitID == retryTarget.commitID
                                    && $0.status == .committed
                            }),
                    "archived failed commit retries through the active journal"
                )
            } else {
                fail(&result, "archived failed record should retry")
            }
        } catch {
            fail(&result, "archived retry test threw: \(error)")
        }

        let retirementURL = directory.appendingPathComponent("committer-retirement-journal.json")
        let retirementDate = Date(timeIntervalSince1970: 1_860_000_000)
        let retirementRequest = makeRequest(
            id: "committer-retirement-target",
            sourceFingerprint: "source-committer-retirement-target",
            createdAt: retirementDate
        )
        let retirementTarget = makeRecord(
            id: "committer-retirement-target",
            updatedAt: retirementDate,
            status: .committed,
            request: retirementRequest
        )
        do {
            try seedArchive(
                target: retirementTarget,
                journalURL: retirementURL,
                baseDate: retirementDate,
                result: &result
            )
            let store = Store()
            let committer = EntryCommitter(store: store, journalURL: retirementURL)
            let outcome = await committer.commit(
                retirementRequest,
                reviewedByUser: true
            )
            if case .committed(let receipt) = outcome {
                let persistedStatus = try EntryJournalStore(fileURL: retirementURL)
                    .record(forCommitID: retirementTarget.commitID)?.status
                pass(
                    &result,
                    receipt.commitID == retirementTarget.commitID
                        && store.transactions.count == 1
                        && persistedStatus == .committed,
                    "reviewed commit can replace an archived missing transaction"
                )
            } else {
                fail(&result, "archived missing committed record should re-commit after review")
            }
        } catch {
            fail(&result, "archived retirement test threw: \(error)")
        }
    }

    private static func seedArchive(
        target: EntryJournalRecord,
        journalURL: URL,
        baseDate: Date,
        result: inout Result
    ) throws {
        let journal = EntryJournalStore(fileURL: journalURL)
        try journal.update { records in
            records.append(target)
            records.append(contentsOf: (0..<1_004).map { index in
                makeRecord(
                    id: "\(target.commitID)-filler-\(index)",
                    updatedAt: baseDate.addingTimeInterval(Double(index + 1))
                )
            })
        }
        let active = EntryJournalStore(fileURL: journalURL).snapshot()
        pass(
            &result,
            !active.contains(where: { $0.commitID == target.commitID }),
            "\(target.commitID) is archived before committer lookup"
        )
        guard try journal.record(forCommitID: target.commitID) == target else {
            fail(&result, "\(target.commitID) is unavailable from archive")
            return
        }
        pass(&result, true, "\(target.commitID) is addressable in the archive")
    }

    private static func makeRequest(
        id: String,
        sourceFingerprint: String?,
        createdAt: Date
    ) -> EntryCommitRequest {
        EntryCommitRequest(
            idempotencyKey: "key-\(id)",
            sourceFingerprint: sourceFingerprint,
            origin: .text,
            entry: makePreparedEntry(updatedAt: createdAt),
            createdAt: createdAt
        )
    }

    private static func makeRecord(
        id: String,
        updatedAt: Date,
        status: EntryJournalRecordStatus = .undone,
        request: EntryCommitRequest? = nil
    ) -> EntryJournalRecord {
        let entry = request?.entry ?? makePreparedEntry(updatedAt: updatedAt)
        let hasCommittedAt = status == .committed || status == .undoing || status == .undone
        return EntryJournalRecord(
            commitID: "commit-\(id)",
            transactionId: "tx-\(id)",
            idempotencyKey: request?.idempotencyKey ?? "key-\(id)",
            contentFingerprint: request?.contentFingerprint ?? "fingerprint-\(id)",
            sourceFingerprint: request?.sourceFingerprint ?? "source-\(id)",
            origin: request?.origin ?? .text,
            entry: entry,
            receiptUri: request?.receiptUri,
            createdAt: request?.createdAt ?? updatedAt,
            expectedRevision: request?.expectedRevision ?? 0,
            status: status,
            updatedAt: updatedAt,
            committedAt: hasCommittedAt ? updatedAt : nil,
            revisionAfterCommit: hasCommittedAt ? 1 : nil,
            undoneAt: status == .undone ? updatedAt : nil
        )
    }

    private static func makePreparedEntry(updatedAt: Date) -> PreparedEntry {
        let extraction = CaptureExtraction(
            source: .text,
            amountYuanText: "-12.50",
            type: .expense,
            dateText: "2026-12-16 12:30",
            merchant: "测试商户",
            categoryHint: "餐饮",
            accountHint: "微信"
        )
        let catalog = LedgerCatalog.defaults
        let plan = EntryPipeline().plan(
            extraction: extraction,
            catalog: catalog,
            now: Date(timeIntervalSince1970: 1_800_000_000)
        )
        guard case .autoPost(_, let entry, _) = plan else {
            preconditionFailure("test fixture must produce a prepared entry")
        }
        return entry
    }

    private static func archiveURL(for journalURL: URL) -> URL {
        journalURL
            .deletingPathExtension()
            .appendingPathExtension("archive")
            .appendingPathExtension("json")
    }

    private static func archiveStoreURL(for journalURL: URL) -> URL {
        archiveURL(for: journalURL)
            .deletingPathExtension()
            .appendingPathExtension("store")
    }

    private static func encodedRecordObjects(
        _ records: [EntryJournalRecord]
    ) throws -> [[String: Any]] {
        let data = try JSONEncoder().encode(records)
        guard let objects = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw TestFixtureError.invalidJSON
        }
        return objects
    }

    private static func encodeDocument(
        recordObjects: [[String: Any]]
    ) throws -> Data {
        try JSONSerialization.data(
            withJSONObject: [
                "schemaVersion": 1,
                "records": recordObjects,
            ],
            options: [.sortedKeys]
        )
    }

    private static func encodeDocument(
        records: [EntryJournalRecord]
    ) throws -> Data {
        try encodeDocument(recordObjects: encodedRecordObjects(records))
    }

    private static func singleQuarantineBackup(
        named name: String,
        in directory: URL
    ) throws -> URL {
        let backups = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            .filter { $0.hasPrefix("\(name).corrupt-") && $0.hasSuffix(".json") }
        guard backups.count == 1 else {
            throw TestFixtureError.unexpectedBackupCount(backups.count)
        }
        return directory.appendingPathComponent(backups[0])
    }

    private static func allFiles(under directory: URL) throws -> [URL] {
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey]
        ) else {
            return []
        }
        var files: [URL] = []
        for case let url as URL in enumerator {
            if (try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile ?? false) {
                files.append(url)
            }
        }
        return files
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

private enum TestFixtureError: Error {
    case invalidJSON
    case unexpectedBackupCount(Int)
}
