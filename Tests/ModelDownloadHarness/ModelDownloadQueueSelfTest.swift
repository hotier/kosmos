import Foundation

enum ModelDownloadQueueSelfTest {
    struct Result {
        var passed = 0
        var failed = 0

        mutating func check(_ condition: Bool, _ message: String) {
            if condition {
                passed += 1
            } else {
                failed += 1
                print("FAIL: \(message)")
            }
        }
    }

    static func run() -> Result {
        var result = Result()
        checkExplicitQueuedAndUntouchedModels(&result)
        checkSingleActiveAndFIFOPromotions(&result)
        checkPauseSemanticsAndReenqueue(&result)
        checkCancelQueuedAndDelete(&result)
        checkStartupRecoveryAndCodable(&result)
        return result
    }

    private static func checkExplicitQueuedAndUntouchedModels(_ result: inout Result) {
        var state = ModelDownloadQueueState()

        result.check(state.activeID == nil, "新状态没有 active")
        result.check(state.queuedIDs.isEmpty, "新状态没有 queued")
        result.check(state.pausedIDs.isEmpty, "新状态没有 paused")
        result.check(state.phase(of: "untouched") == nil, "未点击过的模型不进入队列状态")
        checkInvariants(state, "初始状态", &result)

        let firstStarted = state.enqueue("A")
        result.check(firstStarted == "A", "空闲时显式入队直接成为 active 并返回启动 ID")
        result.check(state.activeID == "A", "A 成为唯一 active")
        result.check(state.phase(of: "B") == nil, "未点击的 B 仍不在状态机中")

        let secondStarted = state.enqueue("B")
        let thirdStarted = state.enqueue("C")
        result.check(secondStarted == nil, "已有 active 时 B 仅排队，不要求立即启动")
        result.check(thirdStarted == nil, "已有 active 时 C 仅排队，不要求立即启动")
        result.check(state.activeID == "A", "排队不会抢占唯一 active")
        result.check(state.queuedIDs == ["B", "C"], "queued 保持显式 FIFO 顺序")
        result.check(state.phase(of: "B") == .queued, "B 显式处于 queued")
        result.check(state.phase(of: "C") == .queued, "C 显式处于 queued")
        result.check(!state.isQueued("A"), "active 不会重复出现在 queued")
        result.check(state.phase(of: "untouched") == nil, "后续入队不会带入未点击模型")
        checkInvariants(state, "显式排队", &result)

        let duplicateStart = state.enqueue("B")
        result.check(duplicateStart == nil, "重复入队 queued 不产生新启动")
        result.check(state.queuedIDs == ["B", "C"], "重复入队不改变 FIFO 顺序")
        result.check(state.enqueue("A") == nil, "重复入队 active 不产生新启动")
        result.check(state.activeID == "A" && state.queuedIDs == ["B", "C"], "重复 enqueue active 保持状态")
        checkInvariants(state, "重复入队", &result)
    }

    private static func checkSingleActiveAndFIFOPromotions(_ result: inout Result) {
        var completeState = ModelDownloadQueueState()
        completeState.enqueue("A")
        completeState.enqueue("B")
        completeState.enqueue("C")

        result.check(completeState.finishActive("B") == nil, "过期完成回调不能释放当前 active")
        result.check(completeState.activeID == "A", "过期完成回调不改变 active")
        result.check(completeState.finishActive("A") == "B", "完成 active 返回 FIFO 下一项 B")
        result.check(completeState.activeID == "B", "B 自动提升为唯一 active")
        result.check(completeState.queuedIDs == ["C"], "完成后 queued 只移除 A")
        result.check(completeState.finishActive("A") == nil, "旧 active ID 的迟到完成回调被忽略")
        result.check(completeState.activeID == "B", "迟到回调不打断新 active")
        result.check(completeState.finishActive("B") == "C", "继续完成 B 返回 C")
        result.check(completeState.finishActive("C") == nil, "最后一项完成后不再返回启动 ID")
        result.check(completeState.activeID == nil && completeState.queuedIDs.isEmpty, "队列完成后清空")
        checkInvariants(completeState, "完成推进", &result)

        var failureState = ModelDownloadQueueState()
        failureState.enqueue("A")
        failureState.enqueue("B")
        failureState.enqueue("C")
        result.check(failureState.failActive("B") == nil, "过期失败回调不能释放当前 active")
        result.check(failureState.failActive("A") == "B", "失败 active 返回 FIFO 下一项 B")
        result.check(failureState.activeID == "B" && failureState.queuedIDs == ["C"], "失败后保持唯一 active")
        result.check(failureState.failActive("B") == "C", "继续失败 B 返回 C")
        result.check(failureState.failActive("C") == nil, "最后一项失败后返回 nil")
        result.check(failureState.activeID == nil && failureState.queuedIDs.isEmpty, "全部失败后清空")
        checkInvariants(failureState, "失败推进", &result)

        var deleteState = ModelDownloadQueueState()
        deleteState.enqueue("A")
        deleteState.enqueue("B")
        deleteState.enqueue("C")
        result.check(deleteState.delete("B") == nil, "删除 queued 不启动其他任务")
        result.check(deleteState.activeID == "A" && deleteState.queuedIDs == ["C"], "删除 queued 只移除目标")
        result.check(deleteState.delete("A") == "C", "删除 active 返回 FIFO 下一项 C")
        result.check(deleteState.activeID == "C" && deleteState.queuedIDs.isEmpty, "删除 active 后 C 自动提升")
        result.check(deleteState.delete("C") == nil, "删除最后一个 active 后返回 nil")
        result.check(deleteState.activeID == nil, "删除最后一个 active 后为空闲")
        checkInvariants(deleteState, "删除推进", &result)
    }

    private static func checkPauseSemanticsAndReenqueue(_ result: inout Result) {
        var state = ModelDownloadQueueState()
        state.enqueue("A")
        state.enqueue("B")
        state.enqueue("C")

        result.check(
            state.pauseActive("B", didReceiveBytes: true) == nil,
            "过期暂停回调不能暂停当前 active"
        )
        result.check(state.activeID == "A" && state.pausedIDs.isEmpty, "过期暂停回调不改变状态")

        let afterPauseWithBytes = state.pauseActive("A", didReceiveBytes: true)
        result.check(afterPauseWithBytes == "B", "暂停 active 返回下一个应启动的 B")
        result.check(state.activeID == "B" && state.queuedIDs == ["C"], "暂停后 B 自动提升")
        result.check(state.phase(of: "A") == .paused, "收到字节的暂停保留 paused 语义")
        result.check(state.pausedIDs == ["A"], "paused 列表仅保留收到字节的 A")
        checkInvariants(state, "带字节暂停", &result)

        let resumedWhileBusy = state.enqueue("A")
        result.check(resumedWhileBusy == nil, "已有 active 时恢复 paused 只重新排队")
        result.check(state.phase(of: "A") == .queued, "恢复后的 A 转为 queued")
        result.check(state.queuedIDs == ["C", "A"], "恢复 paused 排入队列尾部")
        result.check(state.pausedIDs.isEmpty, "恢复排队后不再保留 paused 重复项")
        checkInvariants(state, "暂停任务重新入队", &result)

        result.check(state.finishActive("B") == "C", "恢复 A 后仍先执行原有尾部前项 C")
        result.check(state.finishActive("C") == "A", "C 完成后才轮到尾部 A")
        result.check(state.activeID == "A", "A 最终从队列恢复启动")
        checkInvariants(state, "恢复任务保持 FIFO", &result)

        var noBytesState = ModelDownloadQueueState()
        noBytesState.enqueue("A")
        noBytesState.enqueue("B")
        let afterPauseWithoutBytes = noBytesState.pauseActive("A", didReceiveBytes: false)
        result.check(afterPauseWithoutBytes == "B", "无字节暂停仍启动下一项 B")
        result.check(noBytesState.phase(of: "A") == nil, "未收到字节的暂停不保留 paused")
        result.check(noBytesState.pausedIDs.isEmpty, "未收到字节时 paused 列表保持为空")
        checkInvariants(noBytesState, "无字节暂停", &result)

        var idleState = ModelDownloadQueueState()
        idleState.enqueue("A")
        result.check(idleState.pauseActive("A", didReceiveBytes: true) == nil, "没有下一项时暂停返回 nil")
        result.check(idleState.activeID == nil, "暂停后不存在 active")
        result.check(idleState.phase(of: "A") == .paused, "无下一项时仍保留收到字节的暂停")
        result.check(idleState.enqueue("A") == "A", "空闲时恢复 paused 立即成为 active")
        result.check(idleState.activeID == "A" && idleState.pausedIDs.isEmpty, "恢复 paused 后清除 paused")
        checkInvariants(idleState, "空闲恢复", &result)
    }

    private static func checkCancelQueuedAndDelete(_ result: inout Result) {
        var state = ModelDownloadQueueState()
        state.enqueue("A")
        state.enqueue("B")
        state.enqueue("C")
        state.enqueue("D")

        result.check(!state.cancelQueued("A"), "cancelQueued 不能取消 active")
        result.check(state.activeID == "A", "取消 active 的 queued 请求不改变状态")
        result.check(state.cancelQueued("B"), "cancelQueued 成功移除 queued 的 B")
        result.check(state.queuedIDs == ["C", "D"], "取消 queued 后保持剩余 FIFO")
        result.check(!state.cancelQueued("B"), "重复取消 queued 返回 false")
        result.check(!state.cancelQueued("untouched"), "取消未入队模型返回 false")
        result.check(state.phase(of: "untouched") == nil, "取消未入队模型不会创建状态")
        checkInvariants(state, "取消 queued", &result)

        result.check(state.delete("C") == nil, "删除 queued 的 C 不触发新 active")
        result.check(state.activeID == "A" && state.queuedIDs == ["D"], "删除 queued 后只保留 D")
        result.check(state.delete("untouched") == nil, "删除未入队模型无副作用")
        result.check(state.phase(of: "untouched") == nil, "删除未入队模型仍不创建状态")
        result.check(state.delete("A") == "D", "删除 active A 返回下一项 D")
        result.check(state.activeID == "D" && state.queuedIDs.isEmpty, "删除 active 后 D 成为唯一 active")

        state.enqueue("B")
        state.enqueue("C")
        result.check(state.pauseActive("D", didReceiveBytes: true) == "B", "暂停 D 后启动 B")
        result.check(state.pausedIDs == ["D"], "D 进入 paused")
        result.check(state.delete("D") == nil, "删除 paused 不启动新任务")
        result.check(state.phase(of: "D") == nil, "删除 paused 后彻底移除")
        result.check(state.activeID == "B" && state.queuedIDs == ["C"], "删除 paused 不影响 active/queued")
        result.check(state.delete("B") == "C", "再次删除 active 返回 C")
        result.check(state.activeID == "C", "最终唯一 active 为 C")

        var pausedOnlyState = ModelDownloadQueueState()
        pausedOnlyState.enqueue("P")
        result.check(pausedOnlyState.pauseActive("P", didReceiveBytes: true) == nil, "P 暂停后没有 active")
        result.check(!pausedOnlyState.cancelQueued("P"), "cancelQueued 不能取消 paused")
        result.check(pausedOnlyState.phase(of: "P") == .paused, "拒绝取消后 paused 保持不变")
        result.check(pausedOnlyState.delete("P") == nil && pausedOnlyState.activeID == nil, "删除 paused 后保持空闲")
        checkInvariants(state, "删除与暂停混合状态", &result)
        checkInvariants(pausedOnlyState, "取消 paused 边界", &result)

        var partiallyDownloaded = ModelDownloadQueueState()
        partiallyDownloaded.enqueue("A")
        partiallyDownloaded.enqueue("B")
        partiallyDownloaded.pauseActive("A", didReceiveBytes: true)
        partiallyDownloaded.enqueue("A")
        result.check(
            partiallyDownloaded.cancelQueued("A", restorePaused: true),
            "取消带断点的 queued 任务应成功"
        )
        result.check(
            partiallyDownloaded.phase(of: "A") == .paused,
            "取消带断点的 queued 任务后应回到 paused"
        )
        result.check(
            partiallyDownloaded.activeID == "B",
            "取消 queued 不应打断当前 active"
        )
        checkInvariants(partiallyDownloaded, "取消带断点的 queued 任务", &result)

        var markedPaused = ModelDownloadQueueState()
        markedPaused.enqueue("A")
        markedPaused.enqueue("B")
        markedPaused.markPaused("C")
        markedPaused.markPaused("A")
        markedPaused.markPaused("B")
        result.check(markedPaused.pausedIDs == ["C"], "markPaused 可登记仅有断点的模型")
        result.check(markedPaused.activeID == "A", "markPaused 不改变 active")
        result.check(markedPaused.queuedIDs == ["B"], "markPaused 不改变 queued")
        checkInvariants(markedPaused, "登记磁盘暂停状态", &result)
    }

    private static func checkStartupRecoveryAndCodable(_ result: inout Result) {
        let overlappingSnapshot = ModelDownloadQueueState.Snapshot(
            activeID: "A",
            queuedIDs: ["B", "A", "B", "C", "C"],
            pausedIDs: ["C", "D", "D", "A"]
        )
        let overlappingState = ModelDownloadQueueState(restoring: overlappingSnapshot)
        result.check(overlappingState.activeID == "A", "恢复时保留唯一 active A")
        result.check(overlappingState.queuedIDs == ["B", "C"], "恢复时 queued 去重并保持顺序")
        result.check(overlappingState.pausedIDs == ["D"], "恢复时 paused 去重且移除 active/queued 重叠项")
        checkInvariants(overlappingState, "重叠快照恢复", &result)

        let missingActiveSnapshot = ModelDownloadQueueState.Snapshot(
            activeID: nil,
            queuedIDs: ["", "B", "B", "C"],
            pausedIDs: ["C", "D", "D", "B"]
        )
        let missingActiveState = ModelDownloadQueueState(restoring: missingActiveSnapshot)
        result.check(missingActiveState.activeID == "B", "缺少 active 时提升 queued 首个唯一项")
        result.check(missingActiveState.queuedIDs == ["C"], "提升后 queued 继续去重")
        result.check(missingActiveState.pausedIDs == ["D"], "恢复时丢弃空 ID 与跨集合重复项")
        result.check(Set(missingActiveState.queuedIDs).count == 1, "恢复后 queued 无重复")
        result.check(Set(missingActiveState.pausedIDs).count == 1, "恢复后 paused 无重复")
        checkInvariants(missingActiveState, "缺失 active 恢复", &result)

        let pausedOnlyState = ModelDownloadQueueState(
            restoring: .init(activeID: nil, queuedIDs: [], pausedIDs: ["P", "P", "Q", "Q"])
        )
        result.check(pausedOnlyState.activeID == nil, "仅 paused 的恢复快照不会擅自启动任务")
        result.check(pausedOnlyState.pausedIDs == ["P", "Q"], "仅 paused 恢复时仍去重")
        checkInvariants(pausedOnlyState, "仅 paused 恢复", &result)

        var activeWithPaused = ModelDownloadQueueState(
            restoring: .init(activeID: "A", queuedIDs: [], pausedIDs: ["P"])
        )
        result.check(activeWithPaused.finishActive("A") == nil, "释放 active 不会自动启动 paused")
        result.check(activeWithPaused.activeID == nil && activeWithPaused.pausedIDs == ["P"], "完成后 paused 保持暂停")
        result.check(activeWithPaused.enqueue("A") == "A", "新任务可在 paused 存在时直接启动")
        result.check(activeWithPaused.pausedIDs == ["P"], "新任务启动不影响已有 paused")
        checkInvariants(activeWithPaused, "active 与 paused 共存恢复", &result)

        let encodedState = ModelDownloadQueueState(
            restoring: .init(activeID: "A", queuedIDs: ["B"], pausedIDs: ["P"])
        )
        if let data = try? JSONEncoder().encode(encodedState),
           let decoded = try? JSONDecoder().decode(ModelDownloadQueueState.self, from: data) {
            result.check(decoded == encodedState, "队列状态 JSON 编解码往返一致")
            checkInvariants(decoded, "Codable 往返", &result)
        } else {
            result.check(false, "队列状态 JSON 编解码应成功")
        }

        let corruptedJSON = #"{"activeID":"A","queuedIDs":["B","A","B","C"],"pausedIDs":["C","D","D"]}"#
        if let data = corruptedJSON.data(using: .utf8),
           let decoded = try? JSONDecoder().decode(ModelDownloadQueueState.self, from: data) {
            result.check(decoded.activeID == "A", "损坏持久化数据恢复后仍有唯一 active")
            result.check(decoded.queuedIDs == ["B", "C"], "损坏持久化数据恢复时 queued 去重")
            result.check(decoded.pausedIDs == ["D"], "损坏持久化数据恢复时 paused 去重")
            checkInvariants(decoded, "损坏 JSON 恢复", &result)
        } else {
            result.check(false, "损坏重叠数据仍应可解码并归一化")
        }
    }

    private static func checkInvariants(
        _ state: ModelDownloadQueueState,
        _ context: String,
        _ result: inout Result
    ) {
        result.check(
            Set(state.queuedIDs).count == state.queuedIDs.count,
            "\(context)：queued 不得有重复 ID"
        )
        result.check(
            Set(state.pausedIDs).count == state.pausedIDs.count,
            "\(context)：paused 不得有重复 ID"
        )
        if !state.queuedIDs.isEmpty {
            result.check(state.activeID != nil, "\(context)：存在 queued 时必须存在唯一 active")
        }
        if let activeID = state.activeID {
            result.check(!state.queuedIDs.contains(activeID), "\(context)：active 不得同时位于 queued")
            result.check(!state.pausedIDs.contains(activeID), "\(context)：active 不得同时位于 paused")
        }
        result.check(
            Set(state.queuedIDs).isDisjoint(with: state.pausedIDs),
            "\(context)：queued 与 paused 不得重叠"
        )
    }
}
