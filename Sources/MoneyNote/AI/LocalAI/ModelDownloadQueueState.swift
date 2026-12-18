import Foundation

/// 离线模型下载队列的纯值状态机。
///
/// 不变量：
/// - 最多只有一个 active；
/// - queued 按 FIFO 排列，且不与 active / paused 重复；
/// - paused 只由调用方明确告知“已收到字节”的 active 暂停产生；
/// - 从未进入队列的模型不会出现在任何集合中。
public struct ModelDownloadQueueState: Sendable, Equatable, Codable {
    public enum Phase: String, Sendable, Equatable, Codable {
        case queued
        case active
        case paused
    }

    /// 可持久化 / 可恢复的队列快照。
    public struct Snapshot: Sendable, Equatable, Codable {
        public var activeID: String?
        public var queuedIDs: [String]
        public var pausedIDs: [String]

        public init(
            activeID: String? = nil,
            queuedIDs: [String] = [],
            pausedIDs: [String] = []
        ) {
            self.activeID = activeID
            self.queuedIDs = queuedIDs
            self.pausedIDs = pausedIDs
        }

        private enum CodingKeys: String, CodingKey {
            case activeID
            case queuedIDs
            case pausedIDs
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            activeID = try container.decodeIfPresent(String.self, forKey: .activeID)
            queuedIDs = try container.decodeIfPresent([String].self, forKey: .queuedIDs) ?? []
            pausedIDs = try container.decodeIfPresent([String].self, forKey: .pausedIDs) ?? []
        }
    }

    public private(set) var activeID: String?
    public private(set) var queuedIDs: [String]
    public private(set) var pausedIDs: [String]

    public init() {
        activeID = nil
        queuedIDs = []
        pausedIDs = []
    }

    /// 从持久化快照恢复。重复 ID 按 active → queued → paused 的优先级去重，
    /// 缺少 active 时从 queued 头部提升一项，保证有排队任务时唯一 active 存在。
    public init(restoring snapshot: Snapshot) {
        var seen = Set<String>()
        var restoredActive: String?
        var restoredQueued: [String] = []
        var restoredPaused: [String] = []

        if let id = snapshot.activeID,
           !id.isEmpty,
           seen.insert(id).inserted {
            restoredActive = id
        }
        for id in snapshot.queuedIDs where !id.isEmpty && seen.insert(id).inserted {
            restoredQueued.append(id)
        }
        for id in snapshot.pausedIDs where !id.isEmpty && seen.insert(id).inserted {
            restoredPaused.append(id)
        }

        if restoredActive == nil, !restoredQueued.isEmpty {
            restoredActive = restoredQueued.removeFirst()
        }

        activeID = restoredActive
        queuedIDs = restoredQueued
        pausedIDs = restoredPaused
    }

    public init(from decoder: Decoder) throws {
        let snapshot = try Snapshot(from: decoder)
        self.init(restoring: snapshot)
    }

    public func encode(to encoder: Encoder) throws {
        try snapshot.encode(to: encoder)
    }

    public var snapshot: Snapshot {
        Snapshot(activeID: activeID, queuedIDs: queuedIDs, pausedIDs: pausedIDs)
    }

    public func phase(of id: String) -> Phase? {
        if activeID == id { return .active }
        if queuedIDs.contains(id) { return .queued }
        if pausedIDs.contains(id) { return .paused }
        return nil
    }

    public func isActive(_ id: String) -> Bool {
        activeID == id
    }

    public func isQueued(_ id: String) -> Bool {
        queuedIDs.contains(id)
    }

    public func isPaused(_ id: String) -> Bool {
        pausedIDs.contains(id)
    }

    /// 显式请求下载模型。
    ///
    /// - 空闲时立即成为 active 并返回该 ID；
    /// - 已有 active 时进入 queued 尾部并返回 `nil`；
    /// - 已 queued 或已 active 的重复请求不改变顺序；
    /// - paused 重新入队时移动至 queued 尾部；若此时空闲则直接成为 active。
    @discardableResult
    public mutating func enqueue(_ id: String) -> String? {
        guard !id.isEmpty else { return nil }
        if activeID == id || queuedIDs.contains(id) {
            return nil
        }

        pausedIDs.removeAll { $0 == id }
        if activeID == nil {
            activeID = id
            return id
        }
        queuedIDs.append(id)
        return nil
    }

    /// 暂停 active。只有 `didReceiveBytes == true` 才保留 paused 语义；
    /// 返回已经提升为 active、应由调用方自动启动的下一个 ID。
    @discardableResult
    public mutating func pauseActive(_ id: String, didReceiveBytes: Bool) -> String? {
        guard activeID == id else { return nil }
        activeID = nil
        if didReceiveBytes {
            pausedIDs.removeAll { $0 == id }
            pausedIDs.append(id)
        }
        return startNextIfPossible()
    }

    /// active 下载完成或校验通过后释放当前槽位，并返回下一个应启动的 ID。
    @discardableResult
    public mutating func finishActive(_ id: String) -> String? {
        releaseActive(expectedID: id)
    }

    /// active 下载或校验失败后释放当前槽位，并返回下一个应启动的 ID。
    @discardableResult
    public mutating func failActive(_ id: String) -> String? {
        releaseActive(expectedID: id)
    }

    /// 只取消 queued 中的任务；active / paused / 未入队模型不会被改动。
    /// `restorePaused` 为 true 时，把原本从暂停队列恢复、但还没开始的模型放回 paused。
    @discardableResult
    public mutating func cancelQueued(_ id: String, restorePaused: Bool = false) -> Bool {
        guard let index = queuedIDs.firstIndex(of: id) else { return false }
        queuedIDs.remove(at: index)
        if restorePaused, !pausedIDs.contains(id) {
            pausedIDs.append(id)
        }
        return true
    }

    /// 把磁盘上确实存在未完成文件的模型登记为 paused。
    /// 已经处于 active / queued 时保持原状态，避免破坏唯一活跃任务不变量。
    public mutating func markPaused(_ id: String) {
        guard !id.isEmpty,
              activeID != id,
              !queuedIDs.contains(id),
              !pausedIDs.contains(id) else {
            return
        }
        pausedIDs.append(id)
    }

    /// 删除 active / queued / paused 的模型状态。
    /// 删除 active 时返回已自动提升的下一个 ID；其他情况或不存在时返回 `nil`。
    @discardableResult
    public mutating func delete(_ id: String) -> String? {
        guard !id.isEmpty else { return nil }
        if activeID == id {
            activeID = nil
            return startNextIfPossible()
        }
        if let index = queuedIDs.firstIndex(of: id) {
            queuedIDs.remove(at: index)
            return nil
        }
        pausedIDs.removeAll { $0 == id }
        return nil
    }

    private mutating func releaseActive(expectedID: String) -> String? {
        guard activeID == expectedID else { return nil }
        activeID = nil
        return startNextIfPossible()
    }

    private mutating func startNextIfPossible() -> String? {
        guard activeID == nil, !queuedIDs.isEmpty else { return nil }
        let nextID = queuedIDs.removeFirst()
        activeID = nextID
        return nextID
    }
}
