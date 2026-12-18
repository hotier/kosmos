import Foundation

enum LocalModelSelfTest {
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
        checkCatalog(&result)
        checkLifecyclePolicy(&result)
        return result
    }

    private static func checkCatalog(_ result: inout Result) {
        guard let qwen = ModelCatalog.model("qwen3.5-2b-q4km") else {
            result.check(false, "Qwen3.5 候选模型必须存在")
            return
        }

        result.check(qwen.displayName == "Qwen3.5-2B", "Qwen3.5 显示名称")
        result.check(qwen.isVision, "Qwen3.5 必须是视觉模型")
        result.check(qwen.isCandidate, "Qwen3.5 首轮必须标为候选")
        result.check(qwen.templateFamily == .qwen35ChatML, "Qwen3.5 使用独立模板族")
        result.check(qwen.thinking.mode == .toggleable, "Qwen3.5 thinking 可切换")
        result.check(!qwen.thinking.defaultEnabled, "Qwen3.5 默认关闭 thinking")
        result.check(qwen.bosPolicy == .disabled, "Qwen3.5 禁用自动 BOS")
        result.check(qwen.context.contextLength == 8192, "Qwen3.5 使用 8K 上下文")
        result.check(qwen.context.defaultMaxOutputTokens == 2048, "Qwen3.5 输出预算覆盖深度思考")
        result.check(qwen.context.imageMaxTokens == 2560, "Qwen3.5 限制单图 token 上限")
        result.check(
            qwen.context.contextLength
                >= qwen.context.imageMaxTokens + qwen.context.defaultMaxOutputTokens,
            "Qwen3.5 上下文必须覆盖图片与输出预算"
        )
        result.check(
            qwen.minRAMBytes == 5 * 1024 * 1024 * 1024,
            "Qwen3.5 使用 5 GiB 的系统上报内存门槛"
        )
        result.check(
            qwen.minRAMBytes < 6 * 1024 * 1024 * 1024,
            "Qwen3.5 内存门槛不得卡在 6 GiB 整"
        )
        result.check(
            !ModelCatalog.isCompatible(qwen, reportedMemoryBytes: 4 * 1024 * 1024 * 1024),
            "4 GB 设备不得被 Qwen3.5 误放行"
        )
        result.check(
            !ModelCatalog.isCompatible(qwen, reportedMemoryBytes: 5 * 1024 * 1024 * 1024 - 1),
            "低于 5 GiB 上报值的设备不得放行 Qwen3.5"
        )
        result.check(
            ModelCatalog.isCompatible(qwen, reportedMemoryBytes: 5 * 1024 * 1024 * 1024),
            "达到 5 GiB 上报值的 6 GB 级设备可试用 Qwen3.5"
        )
        result.check(
            ModelCatalog.isCompatible(qwen, reportedMemoryBytes: 5_700_000_000),
            "覆盖 iPhone 14 Pro 扣除系统预留后的常见上报值"
        )
        result.check(ModelContextConfiguration.standard.imageMaxTokens == 0, "旧模型沿用默认图片上限")
        result.check(qwen.totalBytes == 1_949_063_104, "Qwen3.5 模型包总大小")
        result.check(qwen.files.count == 2, "Qwen3.5 包含主模型与视觉投影")

        let llmFiles = qwen.files.filter { $0.role == .llm }
        let projectorFiles = qwen.files.filter { $0.role == .mmproj }
        result.check(llmFiles.count == 1, "Qwen3.5 只有一个主模型文件")
        result.check(projectorFiles.count == 1, "Qwen3.5 只有一个视觉投影文件")

        if let llm = llmFiles.first, let projector = projectorFiles.first {
            result.check(llm.name == "Qwen3.5-2B-Q4_K_M.gguf", "Qwen3.5 主模型文件名")
            result.check(llm.bytes == 1_280_835_840, "Qwen3.5 主模型精确大小")
            result.check(
                llm.sha256 == "aaf42c8b7c3cab2bf3d69c355048d4a0ee9973d48f16c731c0520ee914699223",
                "Qwen3.5 主模型 SHA-256"
            )
            result.check(projector.name == "mmproj-F16.gguf", "Qwen3.5 视觉投影文件名")
            result.check(projector.bytes == 668_227_264, "Qwen3.5 视觉投影精确大小")
            result.check(
                projector.sha256 == "7035e9cb8d7c6a9681d07eef9a364783e86ea4cd73faab2eabb4f43a101830c7",
                "Qwen3.5 视觉投影 SHA-256"
            )
        }

        let modelScopeRevision = "90057e31161eb95cc0bc1413c4f53b44de9b49c8"
        result.check(
            qwen.files.allSatisfy {
                $0.url.contains(modelScopeRevision)
                    && !$0.url.contains("/resolve/master/")
                    && !$0.url.contains("/resolve/main/")
            },
            "Qwen3.5 下载地址必须固定到不可变 revision"
        )

        guard let qwen3 = ModelCatalog.model("qwen3-1.7b-q8") else {
            result.check(false, "Qwen3-1.7B 文字模型必须存在")
            return
        }
        result.check(!qwen3.isVision, "Qwen3-1.7B 必须是纯文字模型")
        result.check(qwen3.context.imageMaxTokens == 0, "Qwen3-1.7B 沿用默认图片上限")
        result.check(qwen3.files.count == 1, "Qwen3-1.7B 只有一个主模型文件")
        if let file = qwen3.files.first {
            let qwen3Revision = "dc80e1956e7551cd4aa5309c914e767b69188639"
            result.check(file.name == "Qwen3-1.7B-Q8_0.gguf", "Qwen3-1.7B 主模型文件名")
            result.check(file.bytes == 1_834_426_016, "Qwen3-1.7B 主模型精确大小")
            result.check(
                file.sha256 == "061b54daade076b5d3362dac252678d17da8c68f07560be70818cace6590cb1a",
                "Qwen3-1.7B 主模型 SHA-256"
            )
            result.check(
                file.url.contains("/resolve/\(qwen3Revision)/")
                    && !file.url.contains("/resolve/master/")
                    && !file.url.contains("/resolve/main/"),
                "Qwen3-1.7B 下载地址必须固定到不可变 revision"
            )
        }

        let legacyContextJSON = #"{"contextLength":4096,"batchSize":4096,"microBatchSize":512,"defaultMaxOutputTokens":512}"#
        let legacyContext = legacyContextJSON.data(using: .utf8).flatMap {
            try? JSONDecoder().decode(ModelContextConfiguration.self, from: $0)
        }
        result.check(
            legacyContext?.imageMaxTokens == 0,
            "旧版上下文配置解码后图片 token 上限回落到默认值"
        )

        let ids = ModelCatalog.builtin.map(\.id)
        result.check(Set(ids).count == ids.count, "内置模型 ID 不得重复")
        for model in ModelCatalog.builtin {
            for file in model.files {
                let digest = file.sha256 ?? ""
                result.check(
                    digest.count == 64 && digest.allSatisfy(\.isHexDigit),
                    "\(model.displayName) / \(file.name) 必须声明 SHA-256"
                )
                result.check(
                    file.url.contains("/resolve/")
                        && !file.url.contains("/resolve/master/")
                        && !file.url.contains("/resolve/main/"),
                    "\(model.displayName) / \(file.name) 下载地址必须固定到不可变 revision"
                )
            }
        }
        if let firstCandidate = ModelCatalog.builtin.firstIndex(where: \.isCandidate) {
            result.check(
                ModelCatalog.builtin[..<firstCandidate].allSatisfy { !$0.isCandidate },
                "稳定模型应排在候选模型之前"
            )
        }
    }

    private static func checkLifecyclePolicy(_ result: inout Result) {
        guard let qwen = ModelCatalog.model("qwen3.5-2b-q4km"),
              let vision = ModelCatalog.model("visionpsy2-850m-q4km") else {
            result.check(false, "生命周期策略需要内置模型")
            return
        }

        var localQwen = AISettings()
        localQwen.mode = .local
        localQwen.localEngine = .miniCPMV
        localQwen.selectedModelId = qwen.id

        var localVision = localQwen
        localVision.selectedModelId = vision.id

        var ruleOnly = localQwen
        ruleOnly.localEngine = .rule

        var cloudQwen = localQwen
        cloudQwen.mode = .cloud

        var autoQwen = localQwen
        autoQwen.mode = .auto
        autoQwen.localEngine = .auto

        let qwenPath = LocalModelLifecyclePolicy.mainModelPath(for: qwen)
        let visionPath = LocalModelLifecyclePolicy.mainModelPath(for: vision)

        result.check(LocalModelLifecyclePolicy.usesOfflineModel(localQwen), "本地指定离线模型可使用离线包")
        result.check(LocalModelLifecyclePolicy.usesOfflineModel(autoQwen), "自动引擎允许离线模型兜底")
        result.check(!LocalModelLifecyclePolicy.usesOfflineModel(cloudQwen), "云端模式不应预占离线模型")
        result.check(!LocalModelLifecyclePolicy.usesOfflineModel(ruleOnly), "规则引擎不需要离线模型")

        result.check(
            LocalModelLifecyclePolicy.settingsTransition(
                oldAI: localQwen,
                newAI: localQwen,
                oldModel: qwen,
                newModel: qwen
            ) == .none,
            "同一模型同一路由不触发卸载"
        )
        result.check(
            LocalModelLifecyclePolicy.settingsTransition(
                oldAI: localQwen,
                newAI: localVision,
                oldModel: qwen,
                newModel: vision
            ) == .unload(expectedModelPath: qwenPath),
            "切换模型只卸载旧模型"
        )
        result.check(
            LocalModelLifecyclePolicy.settingsTransition(
                oldAI: localQwen,
                newAI: cloudQwen,
                oldModel: qwen,
                newModel: qwen
            ) == .unload(expectedModelPath: qwenPath),
            "切到云端释放旧模型"
        )
        result.check(
            LocalModelLifecyclePolicy.settingsTransition(
                oldAI: localQwen,
                newAI: ruleOnly,
                oldModel: qwen,
                newModel: qwen
            ) == .unload(expectedModelPath: qwenPath),
            "切到规则引擎释放旧模型"
        )
        result.check(
            LocalModelLifecyclePolicy.memoryPressureAction(loadedModelPath: qwenPath)
                == .unload(expectedModelPath: qwenPath),
            "内存警告只释放当前活动路径"
        )
        result.check(
            LocalModelLifecyclePolicy.memoryPressureAction(loadedModelPath: nil) == .none,
            "未加载模型时内存警告不产生任务"
        )
        result.check(
            LocalModelLifecyclePolicy.settingsTransition(
                oldAI: cloudQwen,
                newAI: cloudQwen,
                oldModel: qwen,
                newModel: qwen
            ) == .none,
            "云端模式下无关设置更新不重复调度卸载"
        )
        result.check(
            LocalModelLifecyclePolicy.deletionAction(for: vision)
                == .unload(expectedModelPath: visionPath),
            "删除模型前释放同一路径上下文"
        )

        let gate = LocalModelLifecycleGate()
        gate.updateDesiredModelPath(visionPath)
        result.check(gate.allowsUnload(of: qwenPath), "选择新模型后允许卸载旧模型")
        gate.updateDesiredModelPath(qwenPath)
        result.check(!gate.allowsUnload(of: qwenPath), "快速切回旧模型后禁止过期卸载")
        gate.updateDesiredModelPath(nil)
        result.check(gate.allowsUnload(of: qwenPath), "切到云端或关闭后允许卸载")
    }
}
