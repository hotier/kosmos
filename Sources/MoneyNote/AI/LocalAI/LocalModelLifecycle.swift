import Foundation

private let localModelLifecycleGate = LocalModelLifecycleGate()

/// 将卸载放到后台执行，避免 @MainActor 的 Store/View 阻塞，同时只释放预期的活动模型。
@MainActor
enum LocalModelLifecycle {
    static func settingsDidChange(
        oldAI: AISettings,
        newAI: AISettings,
        oldModel: ModelDescriptor?,
        newModel: ModelDescriptor?
    ) {
        localModelLifecycleGate.updateDesiredModelPath(
            LocalModelLifecyclePolicy.desiredOfflineModelPath(
                settings: newAI,
                model: newModel
            )
        )
        let action = LocalModelLifecyclePolicy.settingsTransition(
            oldAI: oldAI,
            newAI: newAI,
            oldModel: oldModel,
            newModel: newModel
        )
        guard case .unload(let expectedModelPath) = action else { return }
        diagLog(
            "LocalModelLifecycle",
            "设置变更，后台释放旧模型 \(oldModel?.displayName ?? "未知")",
            category: .ai
        )
        Task.detached(priority: .utility) {
            let didUnload = LlamaBridge.shared.unload(
                ifLoadedModelPath: expectedModelPath,
                lifecycleGate: localModelLifecycleGate
            )
            diagLog(
                "LocalModelLifecycle",
                didUnload ? "旧模型已卸载" : "模型或配置已变化，跳过过期卸载",
                category: .ai
            )
        }
    }

    static func releaseLoadedModel(reason: String) {
        Task.detached(priority: .userInitiated) {
            let action = LocalModelLifecyclePolicy.memoryPressureAction(
                loadedModelPath: LlamaBridge.shared.loadedModelPathSnapshot()
            )
            guard case .unload(let expectedModelPath) = action else {
                diagLog("LocalModelLifecycle", "内存警告时未加载模型", category: .ai)
                return
            }
            diagLog("LocalModelLifecycle", "\(reason)，后台释放当前模型", category: .ai, level: .warn)
            let didUnload = LlamaBridge.shared.unload(ifLoadedModelPath: expectedModelPath)
            diagLog(
                "LocalModelLifecycle",
                didUnload ? "当前模型已释放" : "模型已切换或释放，跳过重复卸载",
                category: .ai
            )
        }
    }

    static func unloadBeforeDeleting(model: ModelDescriptor) async {
        let action = LocalModelLifecyclePolicy.deletionAction(for: model)
        guard case .unload(let expectedModelPath) = action else { return }
        let didUnload = await Task.detached(priority: .userInitiated) {
            LlamaBridge.shared.unload(ifLoadedModelPath: expectedModelPath)
        }.value
        diagLog(
            "LocalModelLifecycle",
            didUnload ? "删除前已卸载 \(model.displayName)" : "删除前未加载 \(model.displayName)",
            category: .ai
        )
    }
}
