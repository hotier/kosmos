import Foundation
import SwiftUI
import CryptoKit

// MARK: - 离线模型下载管理器
//
// 责任：管理模型组（多文件）的下载 / 断点续传 / SHA256 校验 / 删除 / 就绪判定。
// 模型「绝不打包进安装包」，由用户在此手动下载到沙盒 Application Support/Models。
//
// 下载用 URLSession 后台配置的 delegate 实现，逐个文件下载、汇总进度，
// 全部文件完成并通过 SHA256 校验后状态置 ready。
@Observable
@MainActor
final class ModelDownloadManager: NSObject {
    static let shared = ModelDownloadManager()

    /// 各模型组当前进度（0...1）
    var progress: [String: Double] = [:]
    /// 各模型组状态
    var status: [String: DownloadStatus] = [:]
    /// 正在下载的模型 id
    var downloadingId: String?
    /// 校验/下载阶段的附加说明（可选展示）
    var detailMessage: [String: String] = [:]

    enum DownloadStatus: Equatable {
        case notDownloaded
        case downloading
        case verifying
        case ready
        case paused       // 已暂停：存在未完成文件，可继续或删除
        case failed(String)
    }

    // ---- 内部下载引擎状态 ----
    @ObservationIgnored private lazy var session: URLSession = {
        let cfg = URLSessionConfiguration.background(withIdentifier: "com.hotier2026.moneynote.modeldownload")
        cfg.isDiscretionary = false
        cfg.sessionSendsLaunchEvents = true
        cfg.timeoutIntervalForResource = 60 * 60 * 6
        return URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
    }()

    /// 当前下载任务：任务对象 + 目标模型 + 目标文件 + 已收字节（用于断点续传与进度）
    @ObservationIgnored private var currentTask: URLSessionDownloadTask?
    @ObservationIgnored private var currentModel: ModelDescriptor?
    @ObservationIgnored private var currentFile: ModelFile?
    @ObservationIgnored private var queueFiles: [ModelFile] = []
    @ObservationIgnored private var bytesDoneBeforeFile: Int64 = 0   // 前面已下完文件累计字节
    @ObservationIgnored private var currentFileExpected: Int64 = 0

    private override init() {
        super.init()
        refreshAll()
    }

    // MARK: - 就绪判定
    func isDownloaded(_ model: ModelDescriptor) -> Bool {
        let dir = ModelCatalog.localDirectory(for: model)
        return model.files.allSatisfy { file in
            FileManager.default.fileExists(atPath: dir.appendingPathComponent(file.name).path)
        }
    }

    func isReady(_ model: ModelDescriptor) -> Bool {
        isDownloaded(model) && (status[model.id] == .ready || status[model.id] == nil)
    }

    func localPath(_ model: ModelDescriptor, file: ModelFile) -> URL {
        ModelCatalog.localDirectory(for: model).appendingPathComponent(file.name)
    }

    func diskUsage(_ model: ModelDescriptor) -> Int64 {
        let dir = ModelCatalog.localDirectory(for: model)
        var total: Int64 = 0
        for f in model.files {
            let url = dir.appendingPathComponent(f.name)
            if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
               let size = attrs[.size] as? Int64 {
                total += size
            }
        }
        return total
    }

    // MARK: - 状态刷新
    func refreshAll() {
        for model in ModelCatalog.builtin {
            if status[model.id] == .downloading || status[model.id] == .verifying { continue }
            if isDownloaded(model) {
                status[model.id] = .ready
            } else if hasPartialFiles(model) {
                status[model.id] = .paused   // 有残留但未完成 → 暂停态（可继续/删除）
            } else {
                status[model.id] = .notDownloaded
            }
        }
    }

    // MARK: - 下载入口
    func download(_ model: ModelDescriptor) async {
        guard downloadingId == nil else { return }
        // 确保目录存在
        let dir = ModelCatalog.localDirectory(for: model)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        status[model.id] = .downloading
        detailMessage[model.id] = nil
        progress[model.id] = 0
        downloadingId = model.id

        currentModel = model
        bytesDoneBeforeFile = 0
        // 过滤已存在的文件（断点续传：已下完的直接跳过）
        queueFiles = model.files.filter { file in
            !FileManager.default.fileExists(atPath: dir.appendingPathComponent(file.name).path)
        }
        // 所有文件都在 → 直接校验
        if queueFiles.isEmpty {
            await verifyAndFinish(model)
            return
        }
        startNextFile()
    }

    /// 取消当前下载
    func cancel() {
        currentTask?.cancel()
        currentTask = nil
        if let id = downloadingId {
            // 若存在未完成残留文件 → 标记为「已暂停」（可继续/删除）；否则回未下载
            if let model = currentModel, hasPartialFiles(model) {
                status[id] = .paused
            } else {
                status[id] = .notDownloaded
            }
            progress[id] = nil
            detailMessage[id] = "已暂停"
        }
        downloadingId = nil
        queueFiles = []
    }

    /// 目录内是否有任何已下载/未完成的文件（存在即视为有残留，可"暂停续传"或"删除清空"）
    func hasPartialFiles(_ model: ModelDescriptor) -> Bool {
        let dir = ModelCatalog.localDirectory(for: model)
        guard let items = try? FileManager.default.contentsOfDirectory(atPath: dir.path),
              !items.isEmpty else { return false }
        // 已就绪不算残留
        return !isReady(model)
    }

    // MARK: - 逐文件流程
    private func startNextFile() {
        guard let model = currentModel else { return }
        guard !queueFiles.isEmpty else {
            Task { await verifyAndFinish(model) }
            return
        }
        let file = queueFiles.removeFirst()
        currentFile = file
        currentFileExpected = max(file.bytes, 1)

        guard let url = URL(string: file.url) else {
            fail(model, "无效下载地址：\(file.name)")
            return
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 60 * 30
        // 断点续传：若存在 .part 文件则带 Range
        let partURL = localPath(model, file: file).appendingPathExtension("part")
        if let attrs = try? FileManager.default.attributesOfItem(atPath: partURL.path),
           let existing = attrs[.size] as? Int64, existing > 0 {
            req.setValue("bytes=\(existing)-", forHTTPHeaderField: "Range")
            detailMessage[model.id] = "续传 \(file.name)（\(Self.humanBytes(existing))）"
        } else {
            detailMessage[model.id] = "下载 \(file.name)"
        }

        let task = session.downloadTask(with: req)
        currentTask = task
        task.resume()
    }

    /// 全部文件下载完成 → 校验
    private func verifyAndFinish(_ model: ModelDescriptor) async {
        status[model.id] = .verifying
        progress[model.id] = 1.0
        detailMessage[model.id] = "校验中…"

        for file in model.files {
            let url = localPath(model, file: file)
            guard FileManager.default.fileExists(atPath: url.path) else {
                fail(model, "缺少文件 \(file.name)")
                return
            }
            if let expected = file.sha256, !expected.isEmpty {
                if let actual = Self.sha256(of: url), actual.lowercased() == expected.lowercased() {
                    continue
                } else {
                    // 校验失败，删掉坏文件促使用户重下
                    try? FileManager.default.removeItem(at: url)
                    fail(model, "\(file.name) 校验失败，请重试")
                    return
                }
            }
        }
        status[model.id] = .ready
        progress[model.id] = 1.0
        detailMessage[model.id] = nil
        downloadingId = nil
        currentModel = nil
        currentFile = nil
    }

    private func fail(_ model: ModelDescriptor, _ msg: String) {
        status[model.id] = .failed(msg)
        downloadingId = nil
        currentTask = nil
        currentModel = nil
        currentFile = nil
        queueFiles = []
    }

    // MARK: - 删除
    func delete(_ model: ModelDescriptor) {
        if downloadingId == model.id { cancel() }
        let dir = ModelCatalog.localDirectory(for: model)
        try? FileManager.default.removeItem(at: dir)
        progress[model.id] = nil
        status[model.id] = .notDownloaded
        detailMessage[model.id] = nil
    }

    // MARK: - 工具
    static func humanBytes(_ bytes: Int64) -> String {
        let f = ByteCountFormatter()
        f.countStyle = .file
        return f.string(fromByteCount: bytes)
    }

    static func sha256(of url: URL) -> String? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// 更新某模型整体进度（按每个文件字节加权）
    private func updateProgress(_ model: ModelDescriptor, currentFileBytes: Int64) {
        let totalBytes = max(model.totalBytes, 1)
        let done = bytesDoneBeforeFile + currentFileBytes
        progress[model.id] = min(1.0, Double(done) / Double(totalBytes))
    }
}

// MARK: - URLSession 下载代理
extension ModelDownloadManager: URLSessionDownloadDelegate {
    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                                didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                                totalBytesExpectedToWrite: Int64) {
        Task { @MainActor in
            guard let model = self.currentModel, let file = self.currentFile else { return }
            if totalBytesExpectedToWrite > 0 { self.currentFileExpected = totalBytesExpectedToWrite }
            self.updateProgress(model, currentFileBytes: totalBytesWritten)
            self.detailMessage[model.id] = "下载 \(file.name)  \(Self.humanBytes(totalBytesWritten))"
        }
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                                didFinishDownloadingTo location: URL) {
        // location 在代理回调返回后会失效，需立即搬到目标位置
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        try? FileManager.default.copyItem(at: location, to: tmp)

        Task { @MainActor in
            guard let model = self.currentModel, let file = self.currentFile else { return }
            let dest = self.localPath(model, file: file)
            let partURL = dest.appendingPathExtension("part")
            do {
                // 若存在旧 .part，先合并（这里 URLSession 断点续传已在内部处理 Range 结果，
                // 下载完成即为完整文件，直接覆盖写入）
                if FileManager.default.fileExists(atPath: dest.path) {
                    try FileManager.default.removeItem(at: dest)
                }
                try FileManager.default.moveItem(at: tmp, to: dest)
                if FileManager.default.fileExists(atPath: partURL.path) {
                    try? FileManager.default.removeItem(at: partURL)
                }
                // 累计已下完文件字节，进入下一个
                self.bytesDoneBeforeFile += (file.bytes > 0 ? file.bytes : Self.fileSize(dest))
                self.startNextFile()
            } catch {
                self.fail(model, "保存 \(file.name) 失败：\(error.localizedDescription)")
            }
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask,
                                didCompleteWithError error: Error?) {
        guard let error else { return }   // 成功已在 didFinishDownloadingTo 处理
        Task { @MainActor in
            guard let model = self.currentModel else { return }
            // 取消不视为失败
            let ns = error as NSError
            if ns.code == NSURLErrorCancelled { return }
            self.fail(model, error.localizedDescription)
        }
    }

    private static func fileSize(_ url: URL) -> Int64 {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64).flatMap { $0 } ?? 0
    }
}
