import CryptoKit
import Foundation
import MNDownloadResumeBridge
import SwiftUI

private enum ModelFileVerificationError: LocalizedError, Sendable {
    case missing(String)
    case sizeMismatch(name: String, expected: Int64, actual: Int64)
    case checksumMismatch(String)

    var errorDescription: String? {
        switch self {
        case .missing(let name):
            return "缺少文件 \(name)"
        case .sizeMismatch(let name, let expected, let actual):
            return "\(name) 大小不匹配（期望 \(expected) 字节，实际 \(actual) 字节）"
        case .checksumMismatch(let name):
            return "\(name) 校验失败，请重试"
        }
    }

    var fileName: String? {
        switch self {
        case .missing(let name), .checksumMismatch(let name):
            return name
        case .sizeMismatch(let name, _, _):
            return name
        }
    }
}

private enum ModelDeletionError: LocalizedError, Sendable {
    case alreadyInProgress(String)

    var errorDescription: String? {
        switch self {
        case .alreadyInProgress(let name):
            return "「\(name)」正在删除，请稍候"
        }
    }
}

private struct ModelResumeMetadata: Codable, Sendable {
    var receivedBytes: Int64
    var sessionToken: String
}

private struct PersistedCoordinatorState: Codable, Sendable {
    var schemaVersion: Int
    var queue: ModelDownloadQueueState.Snapshot
    var activeGeneration: UInt64
}

private struct DownloadTaskDescriptor: Sendable, Equatable {
    static let prefix = "mn-model-download"

    var modelID: String
    var fileName: String
    var generation: UInt64

    var encoded: String {
        "\(Self.prefix)|\(modelID)|\(fileName)|\(generation)"
    }

    static func parse(_ raw: String?) -> DownloadTaskDescriptor? {
        guard let raw else { return nil }
        let parts = raw.split(separator: "|", maxSplits: 3, omittingEmptySubsequences: false)
        guard parts.count == 4,
              parts[0] == Self.prefix,
              !parts[1].isEmpty,
              !parts[2].isEmpty,
              let generation = UInt64(parts[3]) else {
            return nil
        }
        return DownloadTaskDescriptor(
            modelID: String(parts[1]),
            fileName: String(parts[2]),
            generation: generation
        )
    }
}

private final class DownloadTaskBox: @unchecked Sendable {
    let task: URLSessionDownloadTask

    init(_ task: URLSessionDownloadTask) {
        self.task = task
    }
}

private final class BackgroundEventTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var pendingCount = 0
    private var sessionFinished = false
    private var completionHandler: (() -> Void)?

    func installCompletionHandler(_ handler: @escaping () -> Void) {
        lock.lock()
        completionHandler = handler
        sessionFinished = false
        lock.unlock()
    }

    func begin() {
        lock.lock()
        pendingCount += 1
        lock.unlock()
    }

    func end() {
        let handlerToRun: (() -> Void)?
        lock.lock()
        pendingCount = max(0, pendingCount - 1)
        if sessionFinished && pendingCount == 0 {
            handlerToRun = completionHandler
            completionHandler = nil
            sessionFinished = false
        } else {
            handlerToRun = nil
        }
        lock.unlock()
        deliver(handlerToRun)
    }

    func markSessionFinished() {
        let handlerToRun: (() -> Void)?
        lock.lock()
        sessionFinished = true
        if pendingCount == 0 {
            handlerToRun = completionHandler
            completionHandler = nil
            sessionFinished = false
        } else {
            handlerToRun = nil
        }
        lock.unlock()
        deliver(handlerToRun)
    }

    private func deliver(_ handler: (() -> Void)?) {
        guard let handler else { return }
        handler()
    }
}

@Observable
@MainActor
final class ModelDownloadManager: NSObject {
    static let shared = ModelDownloadManager()
    static let backgroundSessionIdentifier = "com.hotier2026.moneynote.modeldownload"
    private nonisolated static let resumeSessionToken = UUID().uuidString
    private nonisolated static let backgroundEventTracker = BackgroundEventTracker()

    static func handleBackgroundEvents(completionHandler: @escaping () -> Void) {
        backgroundEventTracker.installCompletionHandler(completionHandler)
        _ = shared.session
    }

    var progress: [String: Double] = [:]
    var receivedBytes: [String: Int64] = [:]
    var status: [String: DownloadStatus] = [:]
    var deletingModelIds: Set<String> = []

    enum DownloadStatus: Equatable {
        case notDownloaded
        case queued
        case downloading
        case pausing
        case paused
        case verifying
        case ready
        case failed(String)
    }

    var downloadingId: String? {
        queueState.activeID
    }

    @ObservationIgnored private lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.background(
            withIdentifier: Self.backgroundSessionIdentifier
        )
        configuration.isDiscretionary = false
        configuration.sessionSendsLaunchEvents = true
        configuration.timeoutIntervalForResource = 60 * 60 * 6
        return URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }()

    @ObservationIgnored private var queueState = ModelDownloadQueueState()
    @ObservationIgnored private var activeGeneration: UInt64 = 0
    @ObservationIgnored private var activeModel: ModelDescriptor?
    @ObservationIgnored private var pendingFiles: [ModelFile] = []
    @ObservationIgnored private var activeFile: ModelFile?
    @ObservationIgnored private var currentTask: URLSessionDownloadTask?
    @ObservationIgnored private var currentTaskIdentifier: Int?
    @ObservationIgnored private var currentVerificationTask: Task<Void, Never>?
    @ObservationIgnored private var completedBytes: Int64 = 0
    @ObservationIgnored private var currentFileBaseBytes: Int64 = 0
    @ObservationIgnored private var currentFileReceivedBytes: Int64 = 0
    @ObservationIgnored private var currentSessionReceivedBytes: Int64 = 0
    @ObservationIgnored private var currentFileResumeUsed = false
    @ObservationIgnored private var currentFileFallbackAttempted = false
    @ObservationIgnored private var lastProgressPublishTime: TimeInterval = 0
    @ObservationIgnored private var isRestoringBackgroundTasks = false
    @ObservationIgnored private var ignoredTaskIdentifiers: Set<Int> = []

    private override init() {
        super.init()
        restorePersistedState()
        beginBackgroundTaskRestore()
    }

    func isDownloaded(_ model: ModelDescriptor) -> Bool {
        isCompleteOnDisk(model)
    }

    func isReady(_ model: ModelDescriptor) -> Bool {
        isCompleteOnDisk(model) && (status[model.id] == .ready || status[model.id] == nil)
    }

    func localPath(_ model: ModelDescriptor, file: ModelFile) -> URL {
        ModelCatalog.localDirectory(for: model).appendingPathComponent(file.name)
    }

    func diskUsage(_ model: ModelDescriptor) -> Int64 {
        let directory = ModelCatalog.localDirectory(for: model)
        var finishedFilesBytes: Int64 = 0
        for file in model.files {
            let url = directory.appendingPathComponent(file.name)
            if let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
               let size = attributes[.size] as? Int64 {
                finishedFilesBytes += size
            }
        }
        // URLSession keeps in-progress bytes outside the model directory. Count
        // the progress we report so storage usage does not look like zero while
        // a large model is partially downloaded.
        let trackedBytes = receivedBytes[model.id] ?? storedBytesOnDisk(for: model)
        return min(model.totalBytes, max(finishedFilesBytes, trackedBytes))
    }

    func queuePosition(for modelID: String) -> Int? {
        guard let index = queueState.queuedIDs.firstIndex(of: modelID) else { return nil }
        return index + 1
    }

    func hasPartialFiles(_ model: ModelDescriptor) -> Bool {
        let directory = ModelCatalog.localDirectory(for: model)
        guard let items = try? FileManager.default.contentsOfDirectory(atPath: directory.path),
              !items.isEmpty else {
            return false
        }
        return !isCompleteOnDisk(model)
    }

    func refreshAll() {
        for model in ModelCatalog.builtin {
            guard !deletingModelIds.contains(model.id) else { continue }
            let id = model.id

            if queueState.isActive(id) {
                if isCompleteOnDisk(model) {
                    if !isRestoringBackgroundTasks,
                       currentTask == nil,
                       currentVerificationTask == nil,
                       status[id] != .verifying {
                        beginVerification()
                    }
                }
                continue
            }

            if queueState.isQueued(id) {
                if isCompleteOnDisk(model) {
                    queueState.cancelQueued(id)
                    status[id] = .ready
                    progress[id] = 1
                    receivedBytes[id] = model.totalBytes
                }
                continue
            }

            if queueState.isPaused(id) {
                guard hasPartialFiles(model) else {
                    queueState.delete(id)
                    status[id] = .notDownloaded
                    progress[id] = nil
                    receivedBytes[id] = nil
                    continue
                }
                status[id] = .paused
                publishStoredProgress(model, force: true)
                continue
            }

            if isCompleteOnDisk(model) {
                status[id] = .ready
                progress[id] = 1
                receivedBytes[id] = model.totalBytes
            } else if hasPartialFiles(model) {
                queueState.markPaused(id)
                status[id] = .paused
                publishStoredProgress(model, force: true)
            } else {
                switch status[id] {
                case .failed:
                    break
                default:
                    status[id] = .notDownloaded
                    progress[id] = nil
                    receivedBytes[id] = nil
                }
            }
        }
        persistCoordinatorState()
    }

    func enqueue(_ model: ModelDescriptor) {
        guard !deletingModelIds.contains(model.id) else { return }
        guard ModelCatalog.isCompatibleWithThisDevice(model) else { return }
        let id = model.id

        if isCompleteOnDisk(model) {
            queueState.delete(id)
            status[id] = .ready
            progress[id] = 1
            receivedBytes[id] = model.totalBytes
            persistCoordinatorState()
            return
        }

        switch status[id] {
        case .downloading, .pausing, .verifying, .queued:
            return
        default:
            break
        }

        let startID = queueState.enqueue(id)
        if let startID {
            activeModel = ModelCatalog.model(startID)
            status[startID] = .downloading
            progress[startID] = progressFromDisk(for: model)
            receivedBytes[startID] = storedBytesOnDisk(for: model)
            if !isRestoringBackgroundTasks {
                startActive(startID, generation: activeGeneration &+ 1)
            }
        } else if queueState.isQueued(id) {
            status[id] = .queued
            progress[id] = progressFromDisk(for: model)
            receivedBytes[id] = storedBytesOnDisk(for: model)
        }
        persistCoordinatorState()
    }

    func cancelQueued(_ model: ModelDescriptor) {
        let id = model.id
        let hasPausedData = hasPartialFiles(model)
        guard queueState.cancelQueued(id, restorePaused: hasPausedData) else { return }

        if hasPausedData {
            status[id] = .paused
            publishStoredProgress(model, force: true)
        } else {
            status[id] = .notDownloaded
            progress[id] = nil
            receivedBytes[id] = nil
        }
        persistCoordinatorState()
    }

    func pause(_ model: ModelDescriptor) async {
        let id = model.id
        guard queueState.isActive(id),
              let activeModel,
              activeModel.id == id,
              status[id] == .downloading else {
            return
        }

        let generation = activeGeneration
        status[id] = .pausing
        let task = await resolveActiveDownloadTask(modelID: id, generation: generation)
        let resolvedFile = task.flatMap {
            resolvedFileAndDescriptor(
                for: $0,
                model: activeModel,
                fallbackGeneration: generation
            )?.file
        } ?? activeFile ?? pendingFiles.first
        guard let activeFile = resolvedFile else {
            let retainedBytes = min(activeModel.totalBytes, storedBytesOnDisk(for: activeModel))
            let nextID = queueState.pauseActive(id, didReceiveBytes: retainedBytes > 0)
            finishPausedModel(
                activeModel,
                retainedBytes: retainedBytes,
                nextID: nextID
            )
            return
        }
        self.activeFile = activeFile
        pendingFiles.removeAll { $0.name == activeFile.name }
        if let task {
            currentFileReceivedBytes = min(
                max(0, activeFile.bytes),
                max(currentFileReceivedBytes, task.countOfBytesReceived)
            )
        }
        let resumeData: Data?
        if let task {
            resumeData = await cancelDownloadTaskProducingResumeData(task)
        } else {
            resumeData = nil
        }

        guard queueState.isActive(id), activeGeneration == generation, status[id] == .pausing else {
            return
        }

        let expectedBytes = activeFile.bytes
        let retainedFileBytes = resumeData == nil
            ? 0
            : min(max(0, currentFileReceivedBytes), max(0, expectedBytes))
        var savedResumeData = false

        if let resumeData, retainedFileBytes > 0 {
            let artifacts = resumeArtifacts(for: activeModel, file: activeFile)
            let metadata = ModelResumeMetadata(
                receivedBytes: retainedFileBytes,
                sessionToken: Self.resumeSessionToken
            )
            do {
                try await Task.detached(priority: .utility) {
                    try Self.writeResumeArtifacts(
                        resumeData: resumeData,
                        metadata: metadata,
                        dataURL: artifacts.data,
                        metadataURL: artifacts.metadata
                    )
                }.value
                savedResumeData = true
            } catch {
                Self.removeResumeArtifacts(
                    dataURL: artifacts.data,
                    metadataURL: artifacts.metadata
                )
                diagLog(
                    "ModelDownload",
                    "保存断点失败 \(activeModel.displayName): \(error.localizedDescription)",
                    category: .model,
                    level: .warn
                )
            }
        } else {
            let artifacts = resumeArtifacts(for: activeModel, file: activeFile)
            Self.removeResumeArtifacts(
                dataURL: artifacts.data,
                metadataURL: artifacts.metadata
            )
        }

        guard queueState.isActive(id), activeGeneration == generation, status[id] == .pausing else {
            return
        }

        let retainedBytes = completedBytes + (savedResumeData ? retainedFileBytes : 0)
        let nextID = queueState.pauseActive(id, didReceiveBytes: retainedBytes > 0)

        finishPausedModel(activeModel, retainedBytes: retainedBytes, nextID: nextID)
    }

    func delete(_ model: ModelDescriptor) async throws {
        let id = model.id
        guard !deletingModelIds.contains(id) else {
            throw ModelDeletionError.alreadyInProgress(model.displayName)
        }
        deletingModelIds.insert(id)
        defer { deletingModelIds.remove(id) }

        let previousStatus = status[id]
        let wasActive = queueState.isActive(id)

        if wasActive {
            cancelActiveWithoutResume()
        }
        let nextID = queueState.delete(id)
        persistCoordinatorState()
        if let nextID {
            startActive(nextID, generation: activeGeneration &+ 1)
        }
        discardStoredResumeData(for: model)

        let directory = ModelCatalog.localDirectory(for: model)
        do {
            try await Task.detached(priority: .utility) {
                try Self.removeItemIfPresent(at: directory)
            }.value
        } catch {
            restoreDeletionFailureState(
                model,
                previousStatus: previousStatus
            )
            diagLog(
                "ModelDownload",
                "删除模型失败 \(model.displayName): \(error.localizedDescription)",
                category: .model,
                level: .error
            )
            persistCoordinatorState()
            throw error
        }

        status[id] = .notDownloaded
        progress[id] = nil
        receivedBytes[id] = nil
        persistCoordinatorState()
        diagLog("ModelDownload", "删除模型 \(model.displayName)", category: .model)
    }

    static func humanBytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }

    private func restorePersistedState() {
        // URLSession resume data contains process-local temp-file references and is
        // best-effort. Never replay it in a new process; running background tasks are
        // reattached by the system through their taskDescription instead.
        for model in ModelCatalog.builtin {
            for file in model.files {
                let artifacts = resumeArtifacts(for: model, file: file)
                Self.removeResumeArtifacts(
                    dataURL: artifacts.data,
                    metadataURL: artifacts.metadata
                )
                try? Self.removeItemIfPresent(
                    at: localPath(model, file: file).appendingPathExtension("part")
                )
            }
        }

        let persisted = Self.loadCoordinatorState()
        let validIDs = Set(ModelCatalog.builtin.map(\.id))
        var snapshot = persisted?.queue ?? ModelDownloadQueueState.Snapshot()

        snapshot.activeID = snapshot.activeID.flatMap { id in
            guard validIDs.contains(id),
                  let model = ModelCatalog.model(id),
                  !isCompleteOnDisk(model) else {
                return nil
            }
            return id
        }
        snapshot.queuedIDs = snapshot.queuedIDs.filter { id in
            guard validIDs.contains(id),
                  let model = ModelCatalog.model(id) else {
                return false
            }
            return !isCompleteOnDisk(model)
        }
        snapshot.pausedIDs = snapshot.pausedIDs.filter { id in
            guard validIDs.contains(id),
                  let model = ModelCatalog.model(id) else {
                return false
            }
            return !isCompleteOnDisk(model) && hasPartialFiles(model)
        }

        let queuedOrPaused = Set(snapshot.queuedIDs + snapshot.pausedIDs + [snapshot.activeID].compactMap { $0 })
        for model in ModelCatalog.builtin
        where !isCompleteOnDisk(model)
            && hasPartialFiles(model)
            && !queuedOrPaused.contains(model.id) {
            snapshot.pausedIDs.append(model.id)
        }

        queueState = ModelDownloadQueueState(restoring: snapshot)
        activeGeneration = persisted?.activeGeneration ?? 0
        isRestoringBackgroundTasks = true

        for model in ModelCatalog.builtin {
            let id = model.id
            if queueState.isActive(id) {
                status[id] = .downloading
                progress[id] = progressFromDisk(for: model)
                receivedBytes[id] = storedBytesOnDisk(for: model)
            } else if queueState.isQueued(id) {
                status[id] = .queued
                progress[id] = progressFromDisk(for: model)
                receivedBytes[id] = storedBytesOnDisk(for: model)
            } else if queueState.isPaused(id) {
                status[id] = .paused
                progress[id] = progressFromDisk(for: model)
                receivedBytes[id] = storedBytesOnDisk(for: model)
            } else if isCompleteOnDisk(model) {
                status[id] = .ready
                progress[id] = 1
                receivedBytes[id] = model.totalBytes
            } else {
                status[id] = .notDownloaded
            }
        }

        if let activeID = queueState.activeID,
           let model = ModelCatalog.model(activeID) {
            activeModel = model
            prepareActiveContext(for: model)
        }
        persistCoordinatorState()
    }

    private func beginBackgroundTaskRestore() {
        Self.backgroundEventTracker.begin()
        let activeSession = session
        activeSession.getAllTasks { [weak self] tasks in
            let boxes = tasks.compactMap { task -> DownloadTaskBox? in
                guard let downloadTask = task as? URLSessionDownloadTask else { return nil }
                return DownloadTaskBox(downloadTask)
            }
            Task { @MainActor [weak self] in
                defer { Self.backgroundEventTracker.end() }
                self?.reconcileBackgroundTasks(boxes)
            }
        }
    }

    private func reconcileBackgroundTasks(_ boxes: [DownloadTaskBox]) {
        isRestoringBackgroundTasks = false

        guard let activeID = queueState.activeID,
              let model = ModelCatalog.model(activeID) else {
            for box in boxes {
                cancelTaskIgnoringCallbacks(box.task)
            }
            return
        }

        let matches = boxes.filter { box in
            if let descriptor = DownloadTaskDescriptor.parse(box.task.taskDescription) {
                return descriptor.modelID == activeID
                    && descriptor.generation == activeGeneration
                    && model.files.contains { $0.name == descriptor.fileName }
            }
            guard let requestURL = box.task.originalRequest?.url else { return false }
            return model.files.contains { file in
                URL(string: file.url)?.absoluteString == requestURL.absoluteString
            }
        }

        for box in boxes where !matches.contains(where: { $0 === box }) {
            cancelTaskIgnoringCallbacks(box.task)
        }
        for box in matches.dropFirst() {
            cancelTaskIgnoringCallbacks(box.task)
        }

        if let box = matches.first,
           let resolved = resolvedFileAndDescriptor(
               for: box.task,
               model: model,
               fallbackGeneration: activeGeneration
           ) {
            let descriptor = resolved.descriptor
            let file = resolved.file
            attachRestoredTask(box.task, descriptor: descriptor, model: model, file: file)
            return
        }

        startActive(activeID, generation: activeGeneration &+ 1)
    }

    private func attachRestoredTask(
        _ task: URLSessionDownloadTask,
        descriptor: DownloadTaskDescriptor,
        model: ModelDescriptor,
        file: ModelFile
    ) {
        activeModel = model
        activeFile = file
        currentTask = task
        currentTaskIdentifier = task.taskIdentifier
        completedBytes = model.files.reduce(0) { total, candidate in
            total + (isCompleteFile(candidate, model: model) ? candidate.bytes : 0)
        }
        pendingFiles = model.files.filter {
            $0.name != file.name && !isCompleteFile($0, model: model)
        }

        let metadata = loadResumeMetadata(for: model, file: file)
        currentFileBaseBytes = metadata?.receivedBytes ?? 0
        currentSessionReceivedBytes = 0
        currentFileReceivedBytes = min(
            max(0, file.bytes),
            max(currentFileBaseBytes, task.countOfBytesReceived)
        )
        currentFileResumeUsed = currentFileBaseBytes > 0
        currentFileFallbackAttempted = false
        status[model.id] = .downloading
        publishProgress(force: true)
        _ = descriptor
    }

    private func startActive(_ modelID: String, generation: UInt64) {
        guard !isRestoringBackgroundTasks,
              queueState.isActive(modelID) else {
            return
        }
        guard let model = ModelCatalog.model(modelID) else {
            let next = queueState.delete(modelID)
            persistCoordinatorState()
            if let next {
                startActive(next, generation: generation &+ 1)
            }
            return
        }
        if activeModel?.id == modelID,
           currentTask != nil
            || currentVerificationTask != nil
            || status[modelID] == .pausing
        {
            return
        }

        activeGeneration = generation
        activeModel = model
        clearFileTransferContext()
        prepareActiveContext(for: model)
        status[model.id] = .downloading
        publishProgress(force: true)
        persistCoordinatorState()

        if pendingFiles.isEmpty {
            beginVerification()
        } else {
            startNextFile()
        }
    }

    private func prepareActiveContext(for model: ModelDescriptor) {
        activeModel = model
        completedBytes = model.files.reduce(0) { total, file in
            total + (isCompleteFile(file, model: model) ? file.bytes : 0)
        }
        pendingFiles = model.files.filter { !isCompleteFile($0, model: model) }
        for file in model.files where isCompleteFile(file, model: model) {
            let artifacts = resumeArtifacts(for: model, file: file)
            Self.removeResumeArtifacts(dataURL: artifacts.data, metadataURL: artifacts.metadata)
        }
        currentFileBaseBytes = 0
        currentFileReceivedBytes = 0
        currentSessionReceivedBytes = 0
        activeFile = nil
        currentTask = nil
        currentTaskIdentifier = nil
        currentFileResumeUsed = false
        currentFileFallbackAttempted = false
    }

    private func startNextFile() {
        guard let model = activeModel,
              queueState.isActive(model.id) else {
            return
        }
        guard !pendingFiles.isEmpty else {
            activeFile = nil
            beginVerification()
            return
        }
        let file = pendingFiles.removeFirst()
        startFile(file, allowResume: true, fallbackAttempted: false)
    }

    private func startFile(
        _ file: ModelFile,
        allowResume: Bool,
        fallbackAttempted: Bool
    ) {
        guard let model = activeModel,
              queueState.isActive(model.id),
              activeGeneration > 0 else {
            return
        }

        activeFile = file
        currentTaskIdentifier = nil
        currentFileReceivedBytes = 0
        currentSessionReceivedBytes = 0
        currentFileBaseBytes = 0
        currentFileResumeUsed = false
        currentFileFallbackAttempted = fallbackAttempted

        do {
            try FileManager.default.createDirectory(
                at: ModelCatalog.localDirectory(for: model),
                withIntermediateDirectories: true
            )
        } catch {
            failActive(
                model,
                message: "无法创建模型目录：\(error.localizedDescription)",
                generation: activeGeneration
            )
            return
        }

        let artifacts = resumeArtifacts(for: model, file: file)
        let task: URLSessionDownloadTask

        if allowResume,
           let saved = loadResumeArtifacts(
               dataURL: artifacts.data,
               metadataURL: artifacts.metadata,
               expectedBytes: file.bytes
           ),
           let resumedTask = MNURLSessionDownloadTaskWithResumeData(
               session,
               saved.data
           ) {
            task = resumedTask
            currentFileBaseBytes = saved.metadata.receivedBytes
            currentFileReceivedBytes = saved.metadata.receivedBytes
            currentFileResumeUsed = true
        } else {
            Self.removeResumeArtifacts(dataURL: artifacts.data, metadataURL: artifacts.metadata)
            guard let url = URL(string: file.url) else {
                failActive(model, message: "无效下载地址：\(file.name)", generation: activeGeneration)
                return
            }
            var request = URLRequest(url: url)
            request.timeoutInterval = 60 * 30
            task = session.downloadTask(with: request)
        }

        task.taskDescription = DownloadTaskDescriptor(
            modelID: model.id,
            fileName: file.name,
            generation: activeGeneration
        ).encoded
        currentTask = task
        currentTaskIdentifier = task.taskIdentifier
        ignoredTaskIdentifiers.remove(task.taskIdentifier)
        status[model.id] = .downloading
        publishProgress(force: true)
        task.resume()
    }

    private func beginVerification() {
        guard let model = activeModel,
              queueState.isActive(model.id) else {
            return
        }
        let modelID = model.id
        let generation = activeGeneration
        currentTask = nil
        currentTaskIdentifier = nil
        status[modelID] = .verifying
        progress[modelID] = 1
        receivedBytes[modelID] = model.totalBytes
        lastProgressPublishTime = 0

        currentVerificationTask = Task { [weak self] in
            await self?.verifyActiveModel(model, generation: generation)
        }
    }

    private func verifyActiveModel(_ model: ModelDescriptor, generation: UInt64) async {
        let failure: ModelFileVerificationError?
        do {
            try await Task.detached(priority: .utility) {
                for file in model.files {
                    try Task.checkCancellation()
                    let url = await MainActor.run {
                        self.localPath(model, file: file)
                    }
                    try Self.verifyFile(
                        at: url,
                        expectedBytes: file.bytes,
                        expectedSHA256: file.sha256
                    )
                }
            }.value
            failure = nil
        } catch is CancellationError {
            return
        } catch let error as ModelFileVerificationError {
            failure = error
        } catch {
            failure = .missing(model.displayName)
        }

        guard queueState.isActive(model.id),
              activeGeneration == generation,
              status[model.id] == .verifying else {
            return
        }
        currentVerificationTask = nil

        if let failure {
            let cleanupMessage = removeCorruptFileIfNeeded(model, failure: failure)
            let message = [failure.localizedDescription, cleanupMessage]
                .compactMap { $0 }
                .joined(separator: "；")
            failActive(model, message: message, generation: generation)
            return
        }

        let nextID = queueState.finishActive(model.id)
        status[model.id] = .ready
        progress[model.id] = 1
        receivedBytes[model.id] = model.totalBytes
        clearActiveContext()
        persistCoordinatorState()
        if let nextID {
            startActive(nextID, generation: activeGeneration &+ 1)
        }
        diagLog("ModelDownload", "下载完成并校验通过 \(model.displayName)", category: .model)
    }

    private func removeCorruptFileIfNeeded(
        _ model: ModelDescriptor,
        failure: ModelFileVerificationError
    ) -> String? {
        guard let name = failure.fileName,
              let file = model.files.first(where: { $0.name == name }) else {
            return nil
        }
        do {
            try Self.removeItemIfPresent(at: localPath(model, file: file))
            return nil
        } catch {
            return "无法清理损坏文件：\(error.localizedDescription)"
        }
    }

    private func failActive(_ model: ModelDescriptor, message: String, generation: UInt64) {
        guard queueState.isActive(model.id),
              activeGeneration == generation else {
            return
        }
        let retainedBytes = min(model.totalBytes, storedBytesOnDisk(for: model))
        let nextID = queueState.failActive(model.id)

        status[model.id] = .failed(message)
        progress[model.id] = retainedBytes > 0
            ? fraction(retainedBytes, of: model.totalBytes)
            : nil
        receivedBytes[model.id] = retainedBytes > 0 ? retainedBytes : nil

        currentVerificationTask?.cancel()
        clearActiveContext()
        persistCoordinatorState()
        if let nextID {
            startActive(nextID, generation: activeGeneration &+ 1)
        }
        diagLog("ModelDownload", "下载失败 \(model.displayName): \(message)", category: .model, level: .error)
    }

    private func finishPausedModel(
        _ model: ModelDescriptor,
        retainedBytes: Int64,
        nextID: String?
    ) {
        if retainedBytes > 0 {
            status[model.id] = .paused
            progress[model.id] = fraction(retainedBytes, of: model.totalBytes)
            receivedBytes[model.id] = retainedBytes
        } else {
            status[model.id] = .notDownloaded
            progress[model.id] = nil
            receivedBytes[model.id] = nil
        }
        clearActiveContext()
        persistCoordinatorState()
        if let nextID {
            startActive(nextID, generation: activeGeneration &+ 1)
        }
    }

    private func resolvedFileAndDescriptor(
        for task: URLSessionDownloadTask,
        model: ModelDescriptor,
        fallbackGeneration: UInt64
    ) -> (file: ModelFile, descriptor: DownloadTaskDescriptor)? {
        if let descriptor = DownloadTaskDescriptor.parse(task.taskDescription) {
            guard descriptor.modelID == model.id,
                  descriptor.generation == fallbackGeneration,
                  let file = model.files.first(where: { $0.name == descriptor.fileName }) else {
                return nil
            }
            return (file, descriptor)
        }

        guard let requestURL = task.originalRequest?.url,
              let file = model.files.first(where: { candidate in
                  URL(string: candidate.url)?.absoluteString == requestURL.absoluteString
              }) else {
            return nil
        }
        return (
            file,
            DownloadTaskDescriptor(
                modelID: model.id,
                fileName: file.name,
                generation: fallbackGeneration
            )
        )
    }

    private func bindActiveFileFromDescription(
        _ description: String?,
        sourceURL: URL? = nil
    ) -> ModelFile? {
        guard let activeModel else {
            return nil
        }
        let file: ModelFile?
        if let descriptor = DownloadTaskDescriptor.parse(description) {
            guard descriptor.modelID == activeModel.id,
                  descriptor.generation == activeGeneration else {
                return nil
            }
            file = activeModel.files.first { $0.name == descriptor.fileName }
        } else if let sourceURL {
            file = activeModel.files.first { candidate in
                URL(string: candidate.url)?.absoluteString == sourceURL.absoluteString
            }
        } else {
            file = nil
        }
        guard let file else { return nil }
        if activeFile == nil {
            activeFile = file
            pendingFiles.removeAll { $0.name == file.name }
        }
        guard activeFile?.name == file.name else { return nil }
        return file
    }

    private func publishStoredProgress(_ model: ModelDescriptor, force: Bool) {
        let stored = min(model.totalBytes, storedBytesOnDisk(for: model))
        receivedBytes[model.id] = stored
        progress[model.id] = fraction(stored, of: model.totalBytes)
        if force {
            lastProgressPublishTime = ProcessInfo.processInfo.systemUptime
        }
    }

    private func publishProgress(force: Bool) {
        guard let model = activeModel,
              let file = activeFile else {
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        guard force
            || now - lastProgressPublishTime >= 0.1
            || currentFileReceivedBytes >= max(0, file.bytes - 1) else {
            return
        }
        let stored = min(model.totalBytes, completedBytes + currentFileReceivedBytes)
        receivedBytes[model.id] = stored
        progress[model.id] = fraction(stored, of: model.totalBytes)
        lastProgressPublishTime = now
    }

    private func handleProgress(
        taskIdentifier: Int,
        description: String?,
        sourceURL: URL?,
        bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard !ignoredTaskIdentifiers.contains(taskIdentifier) else { return }
        guard let activeModel,
              status[activeModel.id] == .downloading || status[activeModel.id] == .pausing,
              let activeFile = bindActiveFileFromDescription(
                  description,
                  sourceURL: sourceURL
              ) else {
            return
        }

        if currentTaskIdentifier == nil {
            currentTaskIdentifier = taskIdentifier
        }
        currentSessionReceivedBytes += max(0, bytesWritten)
        let observed = max(
            currentFileBaseBytes + currentSessionReceivedBytes,
            totalBytesWritten
        )
        let expected = max(activeFile.bytes, totalBytesExpectedToWrite)
        let upperBound = expected > 0 ? expected : activeFile.bytes
        currentFileReceivedBytes = upperBound > 0
            ? min(upperBound, max(0, observed))
            : max(0, observed)
        publishProgress(force: false)
    }

    private func handleDownloadFinished(
        taskIdentifier: Int,
        description: String?,
        sourceURL: URL?,
        temporaryURL: URL
    ) async {
        if ignoredTaskIdentifiers.contains(taskIdentifier) {
            try? Self.removeItemIfPresent(at: temporaryURL)
            return
        }
        guard let activeModel,
              status[activeModel.id] == .downloading,
              let activeFile = bindActiveFileFromDescription(
                  description,
                  sourceURL: sourceURL
              ) else {
            try? Self.removeItemIfPresent(at: temporaryURL)
            return
        }

        let destination = localPath(activeModel, file: activeFile)
        do {
            try Self.removeItemIfPresent(at: destination)
            try FileManager.default.moveItem(at: temporaryURL, to: destination)
            let artifacts = resumeArtifacts(for: activeModel, file: activeFile)
            Self.removeResumeArtifacts(dataURL: artifacts.data, metadataURL: artifacts.metadata)
        } catch {
            try? Self.removeItemIfPresent(at: temporaryURL)
            failActive(
                activeModel,
                message: "保存 \(activeFile.name) 失败：\(error.localizedDescription)",
                generation: activeGeneration
            )
            return
        }

        let savedBytes = activeFile.bytes > 0
            ? activeFile.bytes
            : Self.fileSize(destination)
        completedBytes = min(activeModel.totalBytes, completedBytes + savedBytes)
        pendingFiles.removeAll { $0.name == activeFile.name }
        clearFileTransferContext()
        publishProgress(force: true)

        if pendingFiles.isEmpty {
            beginVerification()
        } else {
            startNextFile()
        }
        _ = taskIdentifier
    }

    private func handleFailure(
        taskIdentifier: Int,
        description: String?,
        sourceURL: URL?,
        message: String,
        resumeData: Data?
    ) async {
        guard !ignoredTaskIdentifiers.contains(taskIdentifier) else { return }
        guard let activeModel,
              status[activeModel.id] == .downloading,
              let activeFile = bindActiveFileFromDescription(
                  description,
                  sourceURL: sourceURL
              ) else {
            return
        }

        if currentFileResumeUsed, !currentFileFallbackAttempted {
            let artifacts = resumeArtifacts(for: activeModel, file: activeFile)
            Self.removeResumeArtifacts(dataURL: artifacts.data, metadataURL: artifacts.metadata)
            startFile(activeFile, allowResume: false, fallbackAttempted: true)
            return
        }

        let generation = activeGeneration
        let partialBytes = min(max(0, currentFileReceivedBytes), max(0, activeFile.bytes))
        if let resumeData, partialBytes > 0 {
            let artifacts = resumeArtifacts(for: activeModel, file: activeFile)
            let metadata = ModelResumeMetadata(
                receivedBytes: partialBytes,
                sessionToken: Self.resumeSessionToken
            )
            do {
                try await Task.detached(priority: .utility) {
                    try Self.writeResumeArtifacts(
                        resumeData: resumeData,
                        metadata: metadata,
                        dataURL: artifacts.data,
                        metadataURL: artifacts.metadata
                    )
                }.value
            } catch {
                Self.removeResumeArtifacts(dataURL: artifacts.data, metadataURL: artifacts.metadata)
            }
        }

        guard queueState.isActive(activeModel.id), activeGeneration == generation else {
            return
        }
        failActive(activeModel, message: message, generation: generation)
        _ = taskIdentifier
    }

    private func handleCancelledTask(
        _ taskIdentifier: Int,
        description: String?,
        sourceURL: URL?
    ) {
        if ignoredTaskIdentifiers.remove(taskIdentifier) != nil {
            return
        }
        guard let model = ModelCatalog.model(queueState.activeID),
              status[model.id] == .downloading,
              bindActiveFileFromDescription(description, sourceURL: sourceURL) != nil else {
            return
        }
        failActive(
            model,
            message: "下载已取消，请重试",
            generation: activeGeneration
        )
        _ = taskIdentifier
    }

    private func resolveActiveDownloadTask(
        modelID: String,
        generation: UInt64
    ) async -> URLSessionDownloadTask? {
        if let currentTask {
            return currentTask
        }
        let boxes: [DownloadTaskBox] = await withCheckedContinuation { continuation in
            session.getAllTasks { tasks in
                continuation.resume(returning: tasks.compactMap {
                    guard let task = $0 as? URLSessionDownloadTask else { return nil }
                    return DownloadTaskBox(task)
                })
            }
        }
        for box in boxes {
            guard let descriptor = DownloadTaskDescriptor.parse(box.task.taskDescription),
                  descriptor.modelID == modelID,
                  descriptor.generation == generation else {
                continue
            }
            currentTask = box.task
            currentTaskIdentifier = box.task.taskIdentifier
            _ = bindActiveFileFromDescription(box.task.taskDescription)
            return box.task
        }
        return nil
    }

    private func cancelDownloadTaskProducingResumeData(
        _ task: URLSessionDownloadTask
    ) async -> Data? {
        ignoredTaskIdentifiers.insert(task.taskIdentifier)
        return await withCheckedContinuation { continuation in
            task.cancel(byProducingResumeData: { data in
                continuation.resume(returning: data)
            })
        }
    }

    private func restoreDeletionFailureState(
        _ model: ModelDescriptor,
        previousStatus: DownloadStatus?
    ) {
        let id = model.id
        if case .failed(let message) = previousStatus, hasPartialFiles(model) {
            status[id] = .failed(message)
        } else if isCompleteOnDisk(model) {
            status[id] = .ready
            progress[id] = 1
            receivedBytes[id] = model.totalBytes
            return
        } else if hasPartialFiles(model) {
            queueState.markPaused(id)
            status[id] = .paused
            publishStoredProgress(model, force: true)
        } else {
            status[id] = .notDownloaded
            progress[id] = nil
            receivedBytes[id] = nil
        }
    }

    private func cancelActiveWithoutResume() {
        activeGeneration &+= 1
        currentVerificationTask?.cancel()
        currentVerificationTask = nil
        if let currentTask {
            cancelTaskIgnoringCallbacks(currentTask)
        }
        clearActiveContext()
    }

    private func cancelTaskIgnoringCallbacks(_ task: URLSessionDownloadTask) {
        ignoredTaskIdentifiers.insert(task.taskIdentifier)
        task.cancel()
    }

    private func discardStoredResumeData(for model: ModelDescriptor) {
        for file in model.files {
            let artifacts = resumeArtifacts(for: model, file: file)
            if let data = try? Data(contentsOf: artifacts.data),
               !data.isEmpty,
               let task = MNURLSessionDownloadTaskWithResumeData(session, data) {
                task.taskDescription = "mn-model-discard"
                ignoredTaskIdentifiers.insert(task.taskIdentifier)
                task.cancel()
            }
            Self.removeResumeArtifacts(
                dataURL: artifacts.data,
                metadataURL: artifacts.metadata
            )
        }
    }

    private func clearActiveContext() {
        activeModel = nil
        pendingFiles = []
        clearFileTransferContext()
    }

    private func clearFileTransferContext() {
        activeFile = nil
        currentTask = nil
        currentTaskIdentifier = nil
        completedBytes = 0
        currentFileBaseBytes = 0
        currentFileReceivedBytes = 0
        currentSessionReceivedBytes = 0
        currentFileResumeUsed = false
        currentFileFallbackAttempted = false
        lastProgressPublishTime = 0
    }

    private func isCompleteOnDisk(_ model: ModelDescriptor) -> Bool {
        model.files.allSatisfy { isCompleteFile($0, model: model) }
    }

    private func isCompleteFile(_ file: ModelFile, model: ModelDescriptor) -> Bool {
        let url = localPath(model, file: file)
        guard FileManager.default.fileExists(atPath: url.path) else {
            return false
        }
        return file.bytes <= 0 || Self.fileSize(url) == file.bytes
    }

    private func storedBytesOnDisk(for model: ModelDescriptor) -> Int64 {
        var stored = model.files.reduce(Int64(0)) { total, file in
            total + (isCompleteFile(file, model: model) ? file.bytes : 0)
        }
        for file in model.files where !isCompleteFile(file, model: model) {
            if let metadata = loadResumeMetadata(for: model, file: file) {
                stored += min(max(0, metadata.receivedBytes), max(0, file.bytes))
                break
            }
        }
        return min(model.totalBytes, stored)
    }

    private func progressFromDisk(for model: ModelDescriptor) -> Double {
        if isCompleteOnDisk(model) { return 1 }
        return fraction(storedBytesOnDisk(for: model), of: model.totalBytes)
    }

    private func fraction(_ bytes: Int64, of total: Int64) -> Double {
        guard total > 0 else { return 0 }
        return min(1, max(0, Double(bytes) / Double(total)))
    }

    private func resumeArtifacts(
        for model: ModelDescriptor,
        file: ModelFile
    ) -> (data: URL, metadata: URL) {
        let directory = ModelCatalog.localDirectory(for: model)
        return (
            directory.appendingPathComponent(".\(file.name).resume"),
            directory.appendingPathComponent(".\(file.name).resume.json")
        )
    }

    private func loadResumeMetadata(
        for model: ModelDescriptor,
        file: ModelFile
    ) -> ModelResumeMetadata? {
        let artifacts = resumeArtifacts(for: model, file: file)
        guard FileManager.default.fileExists(atPath: artifacts.data.path),
              let data = try? Data(contentsOf: artifacts.metadata),
              let metadata = try? JSONDecoder().decode(ModelResumeMetadata.self, from: data),
              metadata.sessionToken == Self.resumeSessionToken,
              metadata.receivedBytes > 0,
              metadata.receivedBytes <= max(0, file.bytes) else {
            return nil
        }
        return metadata
    }

    private func loadResumeArtifacts(
        dataURL: URL,
        metadataURL: URL,
        expectedBytes: Int64
    ) -> (data: Data, metadata: ModelResumeMetadata)? {
        guard let data = try? Data(contentsOf: dataURL),
              !data.isEmpty,
              let metadataData = try? Data(contentsOf: metadataURL),
              let metadata = try? JSONDecoder().decode(ModelResumeMetadata.self, from: metadataData),
              metadata.sessionToken == Self.resumeSessionToken,
              metadata.receivedBytes > 0,
              metadata.receivedBytes <= max(0, expectedBytes) else {
            return nil
        }
        return (data, metadata)
    }

    private func persistCoordinatorState() {
        let payload = PersistedCoordinatorState(
            schemaVersion: 1,
            queue: queueState.snapshot,
            activeGeneration: activeGeneration
        )
        do {
            try Self.writeCoordinatorState(payload)
        } catch {
            diagLog(
                "ModelDownload",
                "保存下载队列失败：\(error.localizedDescription)",
                category: .model,
                level: .warn
            )
        }
    }

    private nonisolated static var coordinatorStateURL: URL {
        ModelCatalog.modelsRoot.appendingPathComponent(".model-download-state.json")
    }

    private nonisolated static func loadCoordinatorState() -> PersistedCoordinatorState? {
        guard let data = try? Data(contentsOf: coordinatorStateURL),
              let payload = try? JSONDecoder().decode(PersistedCoordinatorState.self, from: data),
              payload.schemaVersion == 1 else {
            return nil
        }
        return payload
    }

    private nonisolated static func writeCoordinatorState(
        _ payload: PersistedCoordinatorState
    ) throws {
        let directory = ModelCatalog.modelsRoot
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(payload)
        try data.write(to: coordinatorStateURL, options: .atomic)
    }

    private nonisolated static func writeResumeArtifacts(
        resumeData: Data,
        metadata: ModelResumeMetadata,
        dataURL: URL,
        metadataURL: URL
    ) throws {
        let directory = dataURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try resumeData.write(to: dataURL, options: .atomic)
        let metadataData = try JSONEncoder().encode(metadata)
        try metadataData.write(to: metadataURL, options: .atomic)
    }

    private nonisolated static func removeResumeArtifacts(dataURL: URL, metadataURL: URL) {
        try? removeItemIfPresent(at: dataURL)
        try? removeItemIfPresent(at: metadataURL)
    }

    private nonisolated static func verifyFile(
        at url: URL,
        expectedBytes: Int64,
        expectedSHA256: String?
    ) throws {
        guard FileManager.default.fileExists(atPath: url.path),
              let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let actualBytes = (attributes[.size] as? NSNumber)?.int64Value else {
            throw ModelFileVerificationError.missing(url.lastPathComponent)
        }
        if expectedBytes > 0, actualBytes != expectedBytes {
            throw ModelFileVerificationError.sizeMismatch(
                name: url.lastPathComponent,
                expected: expectedBytes,
                actual: actualBytes
            )
        }
        if let expectedSHA256,
           !expectedSHA256.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            var hasher = SHA256()
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            while true {
                try Task.checkCancellation()
                let data = try handle.read(upToCount: 4 * 1024 * 1024) ?? Data()
                guard !data.isEmpty else { break }
                hasher.update(data: data)
            }
            let actual = hasher.finalize().map { String(format: "%02x", $0) }.joined()
            guard actual.caseInsensitiveCompare(expectedSHA256) == .orderedSame else {
                throw ModelFileVerificationError.checksumMismatch(url.lastPathComponent)
            }
        }
    }

    private nonisolated static func removeItemIfPresent(at url: URL) throws {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: url.path) else { return }
        do {
            try fileManager.removeItem(at: url)
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            return
        } catch {
            throw error
        }
    }

    private nonisolated static func fileSize(_ url: URL) -> Int64 {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attributes[.size] as? NSNumber else {
            return 0
        }
        return size.int64Value
    }
}

extension ModelDownloadManager: URLSessionDownloadDelegate {
    nonisolated func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let identifier = downloadTask.taskIdentifier
        let description = downloadTask.taskDescription
        let sourceURL = downloadTask.originalRequest?.url
        Self.backgroundEventTracker.begin()
        Task { @MainActor [weak self] in
            defer { Self.backgroundEventTracker.end() }
            self?.handleProgress(
                taskIdentifier: identifier,
                description: description,
                sourceURL: sourceURL,
                bytesWritten: bytesWritten,
                totalBytesWritten: totalBytesWritten,
                totalBytesExpectedToWrite: totalBytesExpectedToWrite
            )
        }
    }

    nonisolated func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        let identifier = downloadTask.taskIdentifier
        let description = downloadTask.taskDescription
        let sourceURL = downloadTask.originalRequest?.url
        if let response = downloadTask.response as? HTTPURLResponse,
           !(200..<300).contains(response.statusCode) {
            Self.backgroundEventTracker.begin()
            Task { @MainActor [weak self] in
                defer { Self.backgroundEventTracker.end() }
                await self?.handleFailure(
                    taskIdentifier: identifier,
                    description: description,
                    sourceURL: sourceURL,
                    message: "服务器返回 HTTP \(response.statusCode)",
                    resumeData: nil
                )
            }
            return
        }
        let temporaryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("model-download-\(UUID().uuidString)")
        do {
            try FileManager.default.moveItem(at: location, to: temporaryURL)
        } catch {
            let message = "保存临时下载文件失败：\(error.localizedDescription)"
            Self.backgroundEventTracker.begin()
            Task { @MainActor [weak self] in
                defer { Self.backgroundEventTracker.end() }
                await self?.handleFailure(
                    taskIdentifier: identifier,
                    description: description,
                    sourceURL: sourceURL,
                    message: message,
                    resumeData: nil
                )
            }
            return
        }
        Self.backgroundEventTracker.begin()
        Task { @MainActor [weak self] in
            defer { Self.backgroundEventTracker.end() }
            await self?.handleDownloadFinished(
                taskIdentifier: identifier,
                description: description,
                sourceURL: sourceURL,
                temporaryURL: temporaryURL
            )
        }
    }

    nonisolated func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        guard let error else { return }
        let nsError = error as NSError
        let identifier = task.taskIdentifier
        let description = task.taskDescription
        let sourceURL = task.originalRequest?.url
        if nsError.domain == NSURLErrorDomain, nsError.code == NSURLErrorCancelled {
            Self.backgroundEventTracker.begin()
            Task { @MainActor [weak self] in
                defer { Self.backgroundEventTracker.end() }
                self?.handleCancelledTask(
                    identifier,
                    description: description,
                    sourceURL: sourceURL
                )
            }
            return
        }
        let message = error.localizedDescription
        let resumeData = nsError.userInfo[NSURLSessionDownloadTaskResumeData] as? Data
        Self.backgroundEventTracker.begin()
        Task { @MainActor [weak self] in
            defer { Self.backgroundEventTracker.end() }
            await self?.handleFailure(
                taskIdentifier: identifier,
                description: description,
                sourceURL: sourceURL,
                message: message,
                resumeData: resumeData
            )
        }
    }

    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        Self.backgroundEventTracker.markSessionFinished()
    }
}
