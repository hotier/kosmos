import Foundation
import UIKit
import llama   // <- mn_shim.h（module.modulemap 暴露），符号来自预编译 llama.xcframework

// MARK: - llama.cpp 桥接（走 mn_shim 的纯 C 封装）
//
// 设计：
//   - 不再 dlsym 原始 llama_* 符号。所有调用经 mn_shim（mn_load / mn_gen_text / mn_gen_image），
//     由 C 封装吃掉 llama.cpp 版本差异。
//   - 预编译 xcframework 由 SwiftPM binaryTarget(LlamaFramework) 链接，xtool 构建时自动下载/链接。
//   - 未放 framework / 未链接时：mn_load 返回 NULL → isLoaded=false → 上层 MiniCPMVEngine 降级规则引擎。
//
// 注意：mn_load 较重（会 mmap 模型）。这里只做「符号可用性」级探测，真正加载在 ensureLoaded(modelPath:) 时按需完成并缓存。

final class LlamaGenerationCancellation: @unchecked Sendable {
    let token: OpaquePointer?

    init() {
        token = mn_cancel_token_create()
    }

    func cancel() {
        if let token { mn_cancel_token_cancel(token) }
    }

    var isCancelled: Bool {
        guard let token else { return false }
        return mn_cancel_token_is_cancelled(token) != 0
    }

    deinit {
        if let token { mn_cancel_token_free(token) }
    }
}

/// LlamaBridge 运行配置：由 ModelDescriptor 完整派生，兼容入口回落到历史 ChatML 行为。
struct LlamaModelConfiguration: Hashable, Sendable {
    var modelId: String?
    var templateFamily: ModelTemplateFamily
    var thinking: ModelThinkingConfiguration
    var bosPolicy: ModelBOSPolicy
    var sampling: ModelSamplingConfiguration
    var context: ModelContextConfiguration
    var templateValidation: ModelTemplateValidationMetadata?

    init(model: ModelDescriptor) {
        modelId = model.id
        templateFamily = model.templateFamily
        thinking = model.thinking
        bosPolicy = model.bosPolicy
        sampling = model.sampling
        context = model.context
        templateValidation = model.templateValidation
    }

    static func compatibility(maxTokens: Int = 512, temperature: Float = 0.7) -> LlamaModelConfiguration {
        LlamaModelConfiguration(
            modelId: nil,
            templateFamily: .miniCPMV46ChatML,
            thinking: .toggleableOff,
            bosPolicy: .tokenizerDefault,
            sampling: ModelSamplingConfiguration(
                temperature: temperature,
                topK: 100,
                topP: 0.95,
                minP: 0,
                repeatPenalty: 1.03,
                repeatLastN: 64
            ),
            context: ModelContextConfiguration(
                contextLength: ModelContextConfiguration.standard.contextLength,
                batchSize: ModelContextConfiguration.standard.batchSize,
                microBatchSize: ModelContextConfiguration.standard.microBatchSize,
                defaultMaxOutputTokens: max(1, maxTokens)
            ),
            templateValidation: nil
        )
    }

    private init(
        modelId: String?,
        templateFamily: ModelTemplateFamily,
        thinking: ModelThinkingConfiguration,
        bosPolicy: ModelBOSPolicy,
        sampling: ModelSamplingConfiguration,
        context: ModelContextConfiguration,
        templateValidation: ModelTemplateValidationMetadata?
    ) {
        self.modelId = modelId
        self.templateFamily = templateFamily
        self.thinking = thinking
        self.bosPolicy = bosPolicy
        self.sampling = sampling
        self.context = context
        self.templateValidation = templateValidation
    }

    func effectiveThinking(requested: Bool) -> Bool {
        thinking.effective(requested: requested)
    }
}

private extension ModelTemplateFamily {
    var cValue: mn_prompt_template_family {
        switch self {
        case .qwen3ChatML: return MN_TEMPLATE_QWEN3
        case .qwen35ChatML: return MN_TEMPLATE_QWEN35
        case .visionPsy2ChatML: return MN_TEMPLATE_VISIONPSY2
        case .miniCPMV46ChatML: return MN_TEMPLATE_MINICPMV46
        case .miniCPMV47ChatML: return MN_TEMPLATE_MINICPMV47
        case .lfm3: return MN_TEMPLATE_LFM3
        case .smolVLM2: return MN_TEMPLATE_SMOLVLM2
        }
    }
}

private extension ModelThinkingConfiguration.Mode {
    var cValue: mn_thinking_mode {
        switch self {
        case .unavailable: return MN_THINKING_UNAVAILABLE
        case .forcedOff: return MN_THINKING_FORCED_OFF
        case .toggleable: return MN_THINKING_TOGGLEABLE
        }
    }
}

private extension ModelBOSPolicy {
    var cValue: mn_bos_policy {
        switch self {
        case .tokenizerDefault: return MN_BOS_POLICY_TOKENIZER_DEFAULT
        case .disabled: return MN_BOS_POLICY_DISABLED
        case .templateManaged: return MN_BOS_POLICY_TEMPLATE_MANAGED
        }
    }
}

enum LlamaImageFailure: Equatable, Sendable {
    case cancelled
    case modelLoadFailed
    case visionUnavailable
    case renderFailed
    case tokenizeFailed
    case contextExceeded
    case evaluationFailed
    case decodeFailed
    case generationFailed(code: Int32)
    case emptyOutput

    /// 面向诊断日志与识别失败提示的可读原因。
    var message: String {
        switch self {
        case .cancelled:
            return "识图已停止"
        case .modelLoadFailed:
            return "本地模型加载失败（可能是内存不足或模型文件损坏）"
        case .visionUnavailable:
            return "该模型的视觉组件无法加载（mmproj 不兼容或内存不足）"
        case .renderFailed:
            return "模型的提示词模板无法渲染"
        case .tokenizeFailed:
            return "图片与提示词无法编码（模板不兼容或图片过大）"
        case .contextExceeded:
            return "图片与提示词超出模型上下文上限"
        case .evaluationFailed:
            return "图片编码或图像解码失败"
        case .decodeFailed:
            return "本地视觉模型生成阶段失败"
        case .generationFailed(let code):
            return "本地视觉模型生成失败（错误码 \(code)）"
        case .emptyOutput:
            return "本地视觉模型没有返回内容"
        }
    }
}

struct LlamaImageOutcome: Equatable, Sendable {
    let text: String?
    let failure: LlamaImageFailure?

    static func success(_ text: String) -> LlamaImageOutcome {
        LlamaImageOutcome(text: text, failure: nil)
    }

    static func failed(_ failure: LlamaImageFailure) -> LlamaImageOutcome {
        LlamaImageOutcome(text: nil, failure: failure)
    }
}

/// llama.cpp C API 的 Swift 封装（opaque mn_ctx*）
final class LlamaBridge: @unchecked Sendable {
    static let shared = LlamaBridge()

    /// 是否已成功加载模型（mn_ctx 就绪）。供 UI/引擎跨线程读取时返回加锁快照。
    private var loadedState = false
    var isLoaded: Bool {
        lock.lock(); defer { lock.unlock() }
        return loadedState
    }
    /// framework 二进制是否链接进进程（mn_shim 符号可用）
    private(set) var isLinked = true

    /// 当前持有的上下文句柄（OpaquePointer == mn_ctx*）
    private var ctx: OpaquePointer?
    /// 当前已加载的模型路径，换模型时重载
    private var loadedModelPath: String?
    private var loadedMmprojPath: String?
    private var loadedContext: ModelContextConfiguration?
    private var loadedMetadata: mn_model_metadata?
    private var validatedTemplateKeys: Set<String> = []

    /// 串行化加载/推理/释放（预热线程与识别线程可能并发调）— 可重入
    private let lock = NSRecursiveLock()

    private init() {}

    // MARK: - 加载 / 释放

    /// 按需加载模型（同路径复用，换路径重载）。返回是否就绪。
    @discardableResult
    func ensureLoaded(modelPath: String,
                      mmprojPath: String?,
                      configuration: LlamaModelConfiguration? = nil) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let resolvedContext = configuration?.context ?? .standard
        let requestedMmprojPath: String?
        if let mmprojPath, !mmprojPath.isEmpty {
            requestedMmprojPath = mmprojPath
        } else {
            requestedMmprojPath = nil
        }
        // 已加载视觉投影层的上下文可以直接处理纯文本。聊天传入 nil 时复用
        // 当前视觉上下文，避免“识图 → 聊天”反复释放并重载整个多模态模型。
        let reusesLoadedVisionProjector = requestedMmprojPath == nil
            && loadedMmprojPath != nil
        if loadedState,
           loadedModelPath == modelPath,
           (loadedMmprojPath == requestedMmprojPath || reusesLoadedVisionProjector),
           loadedContext == resolvedContext {
            if let configuration {
                validateTemplateIfNeeded(configuration)
            }
            return true
        }
        // 换模型先释放旧的
        unloadLocked()

        #if DEBUG
        let loadTrace = DebugAITraceStore.shared.begin(
            kind: .modelLoad,
            modelID: configuration?.modelId
                ?? URL(fileURLWithPath: modelPath).deletingPathExtension().lastPathComponent,
            stage: .loadingModel
        )
        #endif
        let threads = Int32(max(2, min(8, ProcessInfo.processInfo.activeProcessorCount - 1)))
        var cContext = mn_context_config(
            n_ctx: Int32(resolvedContext.contextLength),
            n_batch: Int32(resolvedContext.batchSize),
            n_ubatch: Int32(resolvedContext.microBatchSize),
            image_max_tokens: Int32(max(0, resolvedContext.imageMaxTokens))
        )
        let handle: OpaquePointer? = modelPath.withCString { mp in
            if let mm = requestedMmprojPath {
                return mm.withCString { mmp in
                    mn_load_ex(mp, mmp, threads, &cContext)
                }
            } else {
                return mn_load_ex(mp, nil, threads, &cContext)
            }
        }
        guard let handle else {
            loadedState = false
            #if DEBUG
            DebugAITraceStore.shared.finish(
                loadTrace,
                status: .failed,
                stage: .failed,
                error: "mn_load_ex 返回空句柄"
            )
            #endif
            return false
        }
        ctx = handle
        loadedModelPath = modelPath
        loadedMmprojPath = requestedMmprojPath
        loadedContext = resolvedContext
        loadedState = true
        #if DEBUG
        DebugAITraceStore.shared.finish(
            loadTrace,
            status: .succeeded,
            stage: .completed
        )
        #endif
        var metadata = mn_model_metadata()
        if mn_get_model_metadata(handle, &metadata) == 0 {
            loadedMetadata = metadata
        }
        let vision = mn_support_vision(handle) != 0
        diagLog("LlamaBridge", "mn_load ok model=\(modelPath) vision=\(vision) threads=\(threads)", category: .ai)
        if let configuration {
            validateTemplateIfNeeded(configuration)
        }
        return true
    }

    func unload() {
        lock.lock(); defer { lock.unlock() }
        unloadLocked()
    }

    /// 仅当当前活动模型仍是调用方预期的路径时卸载，避免延迟卸载误伤刚加载的新模型。
    @discardableResult
    func unload(ifLoadedModelPath expectedModelPath: String?) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if let expectedModelPath, loadedModelPath != expectedModelPath {
            return false
        }
        unloadLocked()
        return true
    }

    /// 仅当模型不再是当前期望驻留模型时卸载；检查发生在锁内，避免过期卸载误伤新选择。
    @discardableResult
    func unload(
        ifLoadedModelPath expectedModelPath: String?,
        lifecycleGate: LocalModelLifecycleGate
    ) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if let expectedModelPath, loadedModelPath != expectedModelPath {
            return false
        }
        guard lifecycleGate.allowsUnload(of: expectedModelPath) else {
            return false
        }
        unloadLocked()
        return true
    }

    /// 供内存警告等无模型路径上下文的释放请求捕获当前活动模型。
    func loadedModelPathSnapshot() -> String? {
        lock.lock(); defer { lock.unlock() }
        return loadedModelPath
    }

    private func unloadLocked() {
        if let ctx {
            mn_free(ctx)
            diagLog("LlamaBridge", "mn_free \(loadedModelPath ?? "")", category: .ai)
        }
        ctx = nil
        loadedState = false
        loadedModelPath = nil
        loadedMmprojPath = nil
        loadedContext = nil
        loadedMetadata = nil
        validatedTemplateKeys.removeAll()
    }

    /// 加载后校验 GGUF 内嵌模板的架构、长度与关键标记。远端 URL 跟分支浮动时只告警，不阻断。
    private func validateTemplateIfNeeded(_ configuration: LlamaModelConfiguration) {
        guard let ctx, let validation = configuration.templateValidation else { return }
        let key = configuration.modelId
            ?? "\(validation.architecture)|\(validation.expectedLength)|\(validation.requiredMarkers.joined(separator: ","))"
        guard !validatedTemplateKeys.contains(key) else { return }
        validatedTemplateKeys.insert(key)

        let metadata = loadedMetadata ?? mn_model_metadata()
        var architectureBuffer = [CChar](repeating: 0, count: 256)
        architectureBuffer.withUnsafeMutableBufferPointer { buffer in
            _ = mn_copy_model_architecture(ctx, buffer.baseAddress, Int32(buffer.count))
        }
        let architecture = String(
            decoding: architectureBuffer.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) },
            as: UTF8.self
        )

        let templateLength = Int(metadata.chat_template_length)
        var template = ""
        if metadata.chat_template_present != 0, templateLength > 0 {
            var templateBuffer = [CChar](repeating: 0, count: templateLength + 1)
            templateBuffer.withUnsafeMutableBufferPointer { buffer in
                _ = mn_copy_chat_template(ctx, buffer.baseAddress, Int32(buffer.count))
            }
            template = String(
                decoding: templateBuffer.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) },
                as: UTF8.self
            )
        }

        var issues: [String] = []
        if metadata.chat_template_present == 0 || templateLength == 0 {
            issues.append("缺少 tokenizer.chat_template")
        }
        if !validation.architecture.isEmpty, architecture != validation.architecture {
            issues.append("架构不匹配(实际=\(architecture), 期望=\(validation.architecture))")
        }
        if validation.expectedLength > 0, templateLength != validation.expectedLength {
            issues.append("模板长度漂移(实际=\(templateLength), 期望=\(validation.expectedLength))")
        }
        let missingMarkers = validation.requiredMarkers.filter { !template.contains($0) }
        if !missingMarkers.isEmpty {
            issues.append("缺少模板标记=\(missingMarkers.joined(separator: ","))")
        }

        let summary = "模板校验 model=\(configuration.modelId ?? "-") family=\(configuration.templateFamily.rawValue) "
            + "arch=\(architecture.isEmpty ? "<unknown>" : architecture) len=\(templateLength) "
            + "add_bos=\(metadata.add_bos_token) bos=\(metadata.bos_token_id)"
        if issues.isEmpty {
            diagLog("LlamaBridge", "\(summary) OK", category: .ai)
        } else {
            diagLog("LlamaBridge", "\(summary) 告警=\(issues.joined(separator: "; "))", category: .ai, level: .warn)
        }
    }

    private func makeGenerationConfig(
        _ configuration: LlamaModelConfiguration,
        thinking: Bool,
        budget: ModelGenerationBudget
    ) -> mn_generation_config {
        let effectiveThinking = configuration.effectiveThinking(requested: thinking)
        let resolvedBudget = budget.resolved(effectiveThinking: effectiveThinking)
        // 深度思考时给低温度模型一点采样扰动和轻度重复惩罚，降低小模型陷入复读的概率；
        // 思考关闭时保持模型原有参数，不影响结构化输出和快速回答。
        let temperature = effectiveThinking
            ? max(configuration.sampling.temperature, 0.5)
            : configuration.sampling.temperature
        let repeatPenalty = effectiveThinking
            ? max(configuration.sampling.repeatPenalty, 1.05)
            : configuration.sampling.repeatPenalty
        let repeatLastN = effectiveThinking
            ? max(configuration.sampling.repeatLastN, 128)
            : configuration.sampling.repeatLastN
        return mn_generation_config(
            template_family: configuration.templateFamily.cValue,
            thinking_mode: configuration.thinking.mode.cValue,
            thinking_enabled: effectiveThinking ? 1 : 0,
            bos_policy: configuration.bosPolicy.cValue,
            temperature: temperature,
            top_k: Int32(configuration.sampling.topK),
            top_p: configuration.sampling.topP,
            min_p: configuration.sampling.minP,
            repeat_penalty: repeatPenalty,
            repeat_last_n: Int32(repeatLastN),
            thinking_max_tokens: Int32(resolvedBudget.reasoningMaxTokens),
            answer_max_tokens: Int32(resolvedBudget.answerMaxTokens)
        )
    }

    // MARK: - 文本推理

    /// 旧版兼容文本生成。返回 nil 表示未就绪/失败，由上层降级。
    func generate(prompt: String, modelPath: String, mmprojPath: String?,
                  maxTokens: Int = 512, temperature: Float = 0.7) -> String? {
        let configuration = LlamaModelConfiguration.compatibility(
            maxTokens: maxTokens,
            temperature: temperature
        )
        return generate(prompt: prompt, modelPath: modelPath, mmprojPath: mmprojPath,
                        configuration: configuration, maxTokens: maxTokens, thinking: false)
    }

    /// 配置驱动文本生成：模板、thinking、采样、BOS 策略均来自 ModelDescriptor。
    func generate(prompt: String, modelPath: String, mmprojPath: String?,
                  configuration: LlamaModelConfiguration,
                  maxTokens: Int? = nil, thinking: Bool = false) -> String? {
        let resolvedMaxTokens = max(1, maxTokens ?? configuration.context.defaultMaxOutputTokens)
        return generate(prompt: prompt, modelPath: modelPath, mmprojPath: mmprojPath,
                        configuration: configuration, maxTokens: resolvedMaxTokens,
                        thinking: thinking, cancellation: nil)
    }

    func generateCancellable(prompt: String, modelPath: String, mmprojPath: String?,
                             maxTokens: Int = 512, temperature: Float = 0.7) async -> String? {
        let configuration = LlamaModelConfiguration.compatibility(
            maxTokens: maxTokens,
            temperature: temperature
        )
        return await generateCancellable(
            prompt: prompt, modelPath: modelPath, mmprojPath: mmprojPath,
            configuration: configuration, maxTokens: maxTokens, thinking: false
        )
    }

    func generateCancellable(prompt: String, modelPath: String, mmprojPath: String?,
                             configuration: LlamaModelConfiguration,
                             maxTokens: Int? = nil, thinking: Bool = false) async -> String? {
        let resolvedMaxTokens = max(1, maxTokens ?? configuration.context.defaultMaxOutputTokens)
        let cancellation = LlamaGenerationCancellation()
        if Task.isCancelled { cancellation.cancel(); return nil }
        return await withTaskCancellationHandler {
            let result = await Task.detached(priority: .userInitiated) { [self, cancellation] in
                generate(prompt: prompt, modelPath: modelPath, mmprojPath: mmprojPath,
                         configuration: configuration, maxTokens: resolvedMaxTokens,
                         thinking: thinking, cancellation: cancellation)
            }.value
            return Task.isCancelled || cancellation.isCancelled ? nil : result
        } onCancel: {
            cancellation.cancel()
        }
    }

    private func generate(prompt: String, modelPath: String, mmprojPath: String?,
                          configuration: LlamaModelConfiguration, maxTokens: Int, thinking: Bool,
                          cancellation: LlamaGenerationCancellation?) -> String? {
        lock.lock(); defer { lock.unlock() }
        guard cancellation?.isCancelled != true else { return nil }
        guard ensureLoaded(modelPath: modelPath, mmprojPath: mmprojPath, configuration: configuration),
              let ctx else { return nil }
        guard cancellation?.isCancelled != true else { return nil }
        let generationConfig = makeGenerationConfig(
            configuration,
            thinking: thinking,
            budget: .modelDefault(maxTokens)
        )

        let cap = 64 * 1024
        var buf = [CChar](repeating: 0, count: cap)
        let n: Int32 = prompt.withCString { p in
            buf.withUnsafeMutableBufferPointer { bp in
                withUnsafePointer(to: generationConfig) { configPointer in
                    mn_gen_text_ex_cancellable(
                        ctx, p, bp.baseAddress, Int32(cap), Int32(maxTokens),
                        configPointer, cancellation?.token
                    )
                }
            }
        }
        guard n > 0, cancellation?.isCancelled != true else { return nil }
        return String(decoding: buf.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    // MARK: - 流式文本推理（逐 token 回调 → 结构化思考/回答事件）
    func generateStream(prompt: String, modelPath: String, mmprojPath: String?,
                        configuration: LlamaModelConfiguration,
                        budget: ModelGenerationBudget? = nil,
                        thinking: Bool = false,
                        grammar: String? = nil) -> AsyncStream<ModelStreamEvent> {
        let effectiveThinking = configuration.effectiveThinking(requested: thinking)
        let requestedBudget = (
            budget ?? .modelDefault(configuration.context.defaultMaxOutputTokens)
        ).resolved(effectiveThinking: effectiveThinking)
        let cancellation = LlamaGenerationCancellation()
        return AsyncStream { continuation in
            let emitter = ModelStreamEventEmitter(
                initialChannel: effectiveThinking ? .reasoning : .answer,
                continuation: continuation
            )
            let box = StreamTokenBox(cancellation: cancellation) { delta in
                emitter.consume(delta)
            }
            let worker = Task.detached(priority: .userInitiated) { [weak self] in
                guard !Task.isCancelled, !cancellation.isCancelled else {
                    emitter.finish(ModelGenerationCompletion(
                        finishReason: .cancelled,
                        usage: .zero
                    ))
                    continuation.finish()
                    return
                }
                let completion = self?.runEventStream(
                    prompt: prompt,
                    modelPath: modelPath,
                    mmprojPath: mmprojPath,
                    configuration: configuration,
                    budget: requestedBudget,
                    thinking: thinking,
                    emitter: emitter,
                    box: box,
                    grammar: grammar,
                    cancellation: cancellation
                ) ?? ModelGenerationCompletion(
                    finishReason: .failed,
                    usage: .zero
                )
                diagLog(
                    "LlamaBridge",
                    "generateStream raw=\(emitter.rawText.count)字 reason=\(completion.finishReason.rawValue) "
                        + "promptTok=\(completion.usage.promptTokens) "
                        + "generatedTok=\(completion.usage.generatedTokens) "
                        + "reasoningTok=\(completion.usage.reasoningTokens) "
                        + "effectiveMax=\(completion.usage.effectiveMaxTokens)",
                    category: .ai
                )
                emitter.finish(completion)
            }
            continuation.onTermination = { @Sendable _ in
                cancellation.cancel()
                worker.cancel()
            }
        }
    }

    private func generationUsage(_ stats: mn_generation_stats) -> ModelGenerationUsage {
        ModelGenerationUsage(
            promptTokens: Int(stats.prompt_tokens),
            generatedTokens: Int(stats.generated_tokens),
            reasoningTokens: Int(stats.reasoning_tokens),
            effectiveMaxTokens: Int(stats.effective_max_tokens)
        )
    }

    private func generationCompletion(
        _ stats: mn_generation_stats
    ) -> ModelGenerationCompletion {
        let reason: ModelGenerationFinishReason
        switch Int32(stats.finish_reason) {
        case Int32(MN_FINISH_EOS):
            reason = .endOfGeneration
        case Int32(MN_FINISH_MAX_TOKENS):
            reason = .maxTokens
        case Int32(MN_FINISH_THINKING_BUDGET):
            reason = .reasoningBudgetExceeded
        case Int32(MN_FINISH_CONTEXT):
            reason = .contextExhausted
        case Int32(MN_FINISH_OUTPUT_LIMIT):
            reason = .outputLimit
        case Int32(MN_FINISH_CANCELLED):
            reason = .cancelled
        default:
            reason = .failed
        }
        return ModelGenerationCompletion(
            finishReason: reason,
            usage: generationUsage(stats)
        )
    }

    /// 跑一次带预算的流式生成（阻塞在 detached 线程里）；返回可诊断的结束原因。
    private func runEventStream(prompt: String, modelPath: String, mmprojPath: String?,
                                configuration: LlamaModelConfiguration,
                                budget: ModelGenerationBudget, thinking: Bool,
                                emitter: ModelStreamEventEmitter,
                                box: StreamTokenBox, grammar: String? = nil,
                                cancellation: LlamaGenerationCancellation) -> ModelGenerationCompletion {
        lock.lock(); defer { lock.unlock() }
        guard !cancellation.isCancelled else {
            return ModelGenerationCompletion(finishReason: .cancelled, usage: .zero)
        }
        guard ensureLoaded(modelPath: modelPath, mmprojPath: mmprojPath, configuration: configuration),
              let ctx else {
            return ModelGenerationCompletion(finishReason: .failed, usage: .zero)
        }
        guard !cancellation.isCancelled else {
            return ModelGenerationCompletion(finishReason: .cancelled, usage: .zero)
        }
        let generationConfig = makeGenerationConfig(
            configuration,
            thinking: thinking,
            budget: budget
        )

        let cap = 64 * 1024
        var buf = [CChar](repeating: 0, count: cap)
        var stats = mn_generation_stats()
        let userPtr = Unmanaged.passUnretained(box).toOpaque()
        let cb: mn_token_cb = { piece, n, user in
            guard let piece, let user else { return }
            let b = Unmanaged<StreamTokenBox>.fromOpaque(user).takeUnretainedValue()
            b.append(piece: piece, count: Int(n))
        }
        let n: Int32 = prompt.withCString { p in
            buf.withUnsafeMutableBufferPointer { bp in
                if let grammar {
                    return grammar.withCString { g in
                        withUnsafePointer(to: generationConfig) { configPointer in
                            mn_gen_text_stream_ex_cancellable_stats(
                                ctx, p, cb, userPtr, bp.baseAddress, Int32(cap),
                                Int32(budget.maxOutputTokens), configPointer, g,
                                cancellation.token, &stats
                            )
                        }
                    }
                }
                return withUnsafePointer(to: generationConfig) { configPointer in
                    mn_gen_text_stream_ex_cancellable_stats(
                        ctx, p, cb, userPtr, bp.baseAddress, Int32(cap),
                        Int32(budget.maxOutputTokens), configPointer, nil,
                        cancellation.token, &stats
                    )
                }
            }
        }
        if cancellation.isCancelled || Task.isCancelled {
            return ModelGenerationCompletion(finishReason: .cancelled, usage: generationUsage(stats))
        }
        if n < 0, stats.finish_reason == Int32(MN_FINISH_NONE) {
            stats.finish_reason = Int32(MN_FINISH_ERROR)
        }
        return generationCompletion(stats)
    }

    // MARK: - 图文推理（视觉模型）

    func generate(prompt: String, image: UIImage, modelPath: String, mmprojPath: String,
                  maxTokens: Int = 512, temperature: Float = 0.7) -> String? {
        let configuration = LlamaModelConfiguration.compatibility(
            maxTokens: maxTokens,
            temperature: temperature
        )
        return generate(prompt: prompt, image: image, modelPath: modelPath, mmprojPath: mmprojPath,
                        configuration: configuration, maxTokens: maxTokens, thinking: false)
    }

    func generate(prompt: String, image: UIImage, modelPath: String, mmprojPath: String,
                  configuration: LlamaModelConfiguration,
                  maxTokens: Int? = nil, thinking: Bool = false) -> String? {
        let resolvedMaxTokens = max(1, maxTokens ?? configuration.context.defaultMaxOutputTokens)
        return runImageGeneration(
            prompt: prompt, image: image, modelPath: modelPath, mmprojPath: mmprojPath,
            configuration: configuration, maxTokens: resolvedMaxTokens,
            thinking: thinking, cancellation: nil
        ).text
    }

    func generateCancellable(prompt: String, image: UIImage, modelPath: String, mmprojPath: String,
                             maxTokens: Int = 512, temperature: Float = 0.7) async -> String? {
        let configuration = LlamaModelConfiguration.compatibility(
            maxTokens: maxTokens,
            temperature: temperature
        )
        return await generateCancellable(
            prompt: prompt, image: image, modelPath: modelPath, mmprojPath: mmprojPath,
            configuration: configuration, maxTokens: maxTokens, thinking: false
        )
    }

    func generateCancellable(prompt: String, image: UIImage, modelPath: String, mmprojPath: String,
                             configuration: LlamaModelConfiguration,
                             maxTokens: Int? = nil, thinking: Bool = false) async -> String? {
        await generateDetailedCancellable(
            prompt: prompt, image: image, modelPath: modelPath, mmprojPath: mmprojPath,
            configuration: configuration, maxTokens: maxTokens, thinking: thinking
        ).text
    }

    /// 带失败阶段的识图入口：引擎据此区分“模型加载失败 / 视觉组件不可用 / 上下文不足 / 解析失败”。
    func generateDetailedCancellable(prompt: String, image: UIImage, modelPath: String,
                                     mmprojPath: String,
                                     configuration: LlamaModelConfiguration,
                                     maxTokens: Int? = nil,
                                     thinking: Bool = false) async -> LlamaImageOutcome {
        let resolvedMaxTokens = max(1, maxTokens ?? configuration.context.defaultMaxOutputTokens)
        let cancellation = LlamaGenerationCancellation()
        if Task.isCancelled {
            cancellation.cancel()
            return .failed(.cancelled)
        }
        return await withTaskCancellationHandler {
            let result = await Task.detached(priority: .userInitiated) { [self, cancellation] in
                runImageGeneration(
                    prompt: prompt, image: image, modelPath: modelPath, mmprojPath: mmprojPath,
                    configuration: configuration, maxTokens: resolvedMaxTokens,
                    thinking: thinking, cancellation: cancellation
                )
            }.value
            if Task.isCancelled || cancellation.isCancelled {
                return LlamaImageOutcome.failed(.cancelled)
            }
            return result
        } onCancel: {
            cancellation.cancel()
        }
    }

    private func runImageGeneration(prompt: String, image: UIImage, modelPath: String,
                                    mmprojPath: String,
                                    configuration: LlamaModelConfiguration, maxTokens: Int,
                                    thinking: Bool,
                                    cancellation: LlamaGenerationCancellation?) -> LlamaImageOutcome {
        lock.lock(); defer { lock.unlock() }
        guard cancellation?.isCancelled != true else { return .failed(.cancelled) }
        guard ensureLoaded(modelPath: modelPath, mmprojPath: mmprojPath, configuration: configuration),
              let ctx else {
            diagLog(
                "LlamaBridge",
                "识图失败：模型加载失败 model=\(configuration.modelId ?? "-")",
                category: .ai,
                level: .error
            )
            return .failed(.modelLoadFailed)
        }
        guard cancellation?.isCancelled != true else { return .failed(.cancelled) }
        if mn_support_vision(ctx) == 0 {
            diagLog(
                "LlamaBridge",
                "识图失败：视觉组件不可用 model=\(configuration.modelId ?? "-")",
                category: .ai,
                level: .error
            )
            return .failed(.visionUnavailable)
        }
        let generationConfig = makeGenerationConfig(
            configuration,
            thinking: thinking,
            budget: .modelDefault(maxTokens)
        )

        // 保留高层预处理兜底；ModelDescriptor 的模板与 mmproj 元数据决定实际切片。
        let prepared = ImagePreprocess.normalized(image)
        guard let rgb = RGB888Buffer(from: prepared) else {
            diagLog("LlamaBridge", "识图失败：图片转 RGB 缓冲失败", category: .ai, level: .error)
            return .failed(.evaluationFailed)
        }

        let cap = 64 * 1024
        var buf = [CChar](repeating: 0, count: cap)
        let n: Int32 = prompt.withCString { p in
            rgb.bytes.withUnsafeBufferPointer { rp in
                buf.withUnsafeMutableBufferPointer { bp in
                    withUnsafePointer(to: generationConfig) { configPointer in
                        mn_gen_image_ex_cancellable(
                            ctx, p, rp.baseAddress, Int32(rgb.width), Int32(rgb.height),
                            bp.baseAddress, Int32(cap), Int32(maxTokens),
                            configPointer, cancellation?.token
                        )
                    }
                }
            }
        }
        if cancellation?.isCancelled == true || n == Int32(MN_GEN_CANCELLED) {
            return .failed(.cancelled)
        }
        if n == 0 {
            diagLog("LlamaBridge", "识图失败：模型返回空内容", category: .ai, level: .error)
            return .failed(.emptyOutput)
        }
        if n < 0 {
            let failure = Self.imageFailure(for: n)
            diagLog(
                "LlamaBridge",
                "识图失败 code=\(n) 原因=\(failure.message) "
                    + "model=\(configuration.modelId ?? "-") "
                    + "image=\(rgb.width)x\(rgb.height) prompt=\(prompt.count)字 maxTokens=\(maxTokens)",
                category: .ai,
                level: .error
            )
            return .failed(failure)
        }
        let text = String(
            decoding: buf.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) },
            as: UTF8.self
        )
        return .success(text)
    }

    private static func imageFailure(for code: Int32) -> LlamaImageFailure {
        switch code {
        case Int32(MN_IMAGE_ERR_INVALID):
            return .generationFailed(code: code)
        case Int32(MN_IMAGE_ERR_RENDER):
            return .renderFailed
        case Int32(MN_IMAGE_ERR_TOKENIZE):
            return .tokenizeFailed
        case Int32(MN_IMAGE_ERR_CONTEXT):
            return .contextExceeded
        case Int32(MN_IMAGE_ERR_MTMD):
            return .visionUnavailable
        case Int32(MN_IMAGE_ERR_EVAL):
            return .evaluationFailed
        case Int32(MN_IMAGE_ERR_DECODE):
            return .decodeFailed
        default:
            return .generationFailed(code: code)
        }
    }
}

/// 流式 token 的 UTF-8 边界盒：C 回调给 piece(bytes) → 拼接合法字符 → 吐增量文本
final class StreamTokenBox: @unchecked Sendable {
    private let cancellation: LlamaGenerationCancellation?
    private let onDelta: @Sendable (String) -> Void
    private var pendingBytes = Data()

    init(cancellation: LlamaGenerationCancellation? = nil,
         onDelta: @escaping @Sendable (String) -> Void) {
        self.cancellation = cancellation
        self.onDelta = onDelta
    }

    func append(piece: UnsafePointer<CChar>, count: Int) {
        guard cancellation?.isCancelled != true else { return }
        pendingBytes.append(contentsOf: UnsafeRawBufferPointer(start: piece, count: count))
        let completeCount = Self.completeUTF8PrefixLength(pendingBytes)
        guard completeCount > 0 else { return }

        let complete = pendingBytes.prefix(completeCount)
        let delta = String(decoding: complete, as: UTF8.self)
        pendingBytes.removeFirst(completeCount)
        if !delta.isEmpty {
            onDelta(delta)
        }
    }

    /// 只返回已经完整到达的 UTF-8 字符前缀；把跨 token 的多字节尾段留到下一次回调。
    private static func completeUTF8PrefixLength(_ data: Data) -> Int {
        let bytes = Array(data)
        var index = 0
        while index < bytes.count {
            let lead = bytes[index]
            let length: Int
            switch lead {
            case 0x00...0x7F:
                length = 1
            case 0xC2...0xDF:
                length = 2
            case 0xE0...0xEF:
                length = 3
            case 0xF0...0xF4:
                length = 4
            default:
                index += 1
                continue
            }

            guard index + length <= bytes.count else { return index }
            var valid = true
            if length > 1 {
                for offset in 1..<length where bytes[index + offset] & 0xC0 != 0x80 {
                    valid = false
                    break
                }
            }
            index += valid ? length : 1
        }
        return index
    }
}

// MARK: - 图像预处理

enum ImagePreprocess {
    /// 官方 demo 不缩放原图，直接交给 mtmd 自行切片（llava-uhd，max_slice_nums 来自 mmproj 元数据）。
    /// 这里仅设一个很高的上限（2560）防止超大图；正常手机截图(≤2556)基本原样。
    static func normalized(_ image: UIImage, maxEdge: CGFloat = 2560) -> UIImage {
        let size = image.size
        let longest = max(size.width, size.height)
        guard longest > maxEdge else { return image }
        let scale = maxEdge / longest
        let newSize = CGSize(width: size.width * scale, height: size.height * scale)
        let renderer = UIGraphicsImageRenderer(size: newSize)
        return renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: newSize))
        }
    }
}

/// UIImage → RGB888 紧凑缓冲（w*h*3，行优先），供 mn_gen_image 使用。
struct RGB888Buffer {
    let bytes: [UInt8]
    let width: Int
    let height: Int

    init?(from image: UIImage) {
        guard let cg = image.cgImage else { return nil }
        let w = cg.width, h = cg.height
        guard w > 0, h > 0 else { return nil }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        // noneSkipLast：32bit，每像素 RGBA 布局，A 未用，便于抽取 RGB
        guard let drawCtx = CGContext(
            data: nil, width: w, height: h,
            bitsPerComponent: 8, bytesPerRow: w * 4,
            space: colorSpace, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return nil }
        drawCtx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))

        guard let raw = drawCtx.data else { return nil }
        let src = raw.bindMemory(to: UInt8.self, capacity: w * h * 4)
        var out = [UInt8](repeating: 0, count: w * h * 3)
        for i in 0..<(w * h) {
            out[i * 3 + 0] = src[i * 4 + 0]
            out[i * 3 + 1] = src[i * 4 + 1]
            out[i * 3 + 2] = src[i * 4 + 2]
        }
        self.bytes = out
        self.width = w
        self.height = h
    }
}
