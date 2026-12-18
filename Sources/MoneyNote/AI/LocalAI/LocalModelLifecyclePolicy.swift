import Foundation

enum LocalModelLifecycleAction: Equatable, Sendable {
    case none
    case unload(expectedModelPath: String?)
}

/// 保存最新期望驻留的模型路径，用于丢弃 A→B→A 或 A→云端→A 产生的过期卸载。
final class LocalModelLifecycleGate: @unchecked Sendable {
    private let lock = NSLock()
    private var desiredModelPath: String?

    func updateDesiredModelPath(_ path: String?) {
        lock.lock()
        defer { lock.unlock() }
        desiredModelPath = path
    }

    func allowsUnload(of expectedModelPath: String?) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return expectedModelPath != desiredModelPath
    }
}

/// 纯策略层：决定何时需要卸载，以及应卸载哪一个活动模型。
enum LocalModelLifecyclePolicy {
    static func usesOfflineModel(_ settings: AISettings) -> Bool {
        guard settings.mode == .local || settings.mode == .auto else {
            return false
        }
        return settings.localEngine == .miniCPMV || settings.localEngine == .auto
    }

    static func desiredOfflineModelPath(
        settings: AISettings,
        model: ModelDescriptor?
    ) -> String? {
        guard usesOfflineModel(settings), let model else { return nil }
        return mainModelPath(for: model)
    }

    static func mainModelPath(for model: ModelDescriptor) -> String? {
        guard let file = model.files.first(where: { $0.role == .llm }) ?? model.files.first else {
            return nil
        }
        return ModelCatalog.localDirectory(for: model)
            .appendingPathComponent(file.name)
            .path
    }

    static func settingsTransition(
        oldAI: AISettings,
        newAI: AISettings,
        oldModel: ModelDescriptor?,
        newModel: ModelDescriptor?
    ) -> LocalModelLifecycleAction {
        guard let oldModel else { return .none }
        let oldUsesOfflineModel = usesOfflineModel(oldAI)
        guard oldUsesOfflineModel else { return .none }
        let modelChanged = oldModel.id != newModel?.id
        let newUsesOfflineModel = usesOfflineModel(newAI)
        guard modelChanged || !newUsesOfflineModel else { return .none }
        return .unload(expectedModelPath: mainModelPath(for: oldModel))
    }

    static func memoryPressureAction(loadedModelPath: String?) -> LocalModelLifecycleAction {
        guard let loadedModelPath else { return .none }
        return .unload(expectedModelPath: loadedModelPath)
    }

    static func deletionAction(for model: ModelDescriptor) -> LocalModelLifecycleAction {
        guard let path = mainModelPath(for: model) else { return .none }
        return .unload(expectedModelPath: path)
    }
}
