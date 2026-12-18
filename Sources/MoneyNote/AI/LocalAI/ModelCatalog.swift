import Foundation

// MARK: - 离线模型清单
//
// 设计要点：
// - 离线模型「绝不打包进安装包」，由用户在 设置 → AI 记账 中手动下载。
// - 内置「视觉多模态」与「纯文字」两类模型；视觉模型可理解截图并做文字记账，
//   文字模型只用于对话与工具调用。全部 GGUF，复用同一套 llama.cpp + mtmd 运行时。
// - 按「性能 / 内存占用」划分推荐优先级（priority 越小越优先）。
// - 全部下载体积 < 2GB（以下 bytes 取自 ModelScope 魔搭实测文件大小）。
// - 下载源用 ModelScope 镜像（国内可达）；正式分发可换自建 CDN。
//
// 体积参考（LLM 主体 + mmproj 视觉层，均已实测）：
//   Qwen3.5-2B       : Q4_K_M 1.28GB + mmproj-F16 0.67GB ≈ 1.95GB
//   MiniCPM-V 4.7-1B : Q4_K_M 672MB + mmproj-f16-4x 901MB ≈ 1.57GB
//   MiniCPM-V 4.6    : Q4_K_M 529MB + mmproj-f16 1109MB ≈ 1.64GB
//   LFM3-VL-2B       : Q4_K_M 1100MB + mmproj-Q8 203MB ≈ 1.30GB
//   SmolVLM2-500M    : Q8_0 437MB + mmproj-Q8 109MB ≈ 0.55GB

/// 模型能力（由 ModelDescriptor.capability 决定）
enum ModelCapability: String, Codable, Sendable {
    case vision   // 视觉多模态：可喂图（截图理解记账）+ 文字
    case text     // 纯文本：文字 Agent（规划 / 工具调用）—— 不能喂图

    var label: String {
        switch self {
        case .vision: return "视觉理解（截图+文字）"
        case .text: return "文字 Agent（工具调用）"
        }
    }
}

/// 内嵌 GGUF chat template 对应的精确渲染族。
/// 每个内置模型显式声明自己的族，禁止再根据模型 id 子串推断。
enum ModelTemplateFamily: String, Codable, Hashable, Sendable {
    case qwen3ChatML = "qwen3-chatml"
    case qwen35ChatML = "qwen35-chatml"
    case visionPsy2ChatML = "visionpsy2-chatml"
    case miniCPMV46ChatML = "minicpm-v46-chatml"
    case miniCPMV47ChatML = "minicpm-v47-chatml"
    case lfm3
    case smolVLM2 = "smolvlm2"
}

/// thinking 能力与模板模式。
/// - unavailable：模板没有 thinking 概念（SmolVLM2），任何请求都无效果。
/// - forcedOff：模板强制预填空 think 块（VisionPsy2 / MiniCPM-V 4.7）。
/// - toggleable：由 enable_thinking 控制（Qwen3 / MiniCPM-V 4.6 / LFM3）。
struct ModelThinkingConfiguration: Codable, Hashable, Sendable {
    enum Mode: String, Codable, Hashable, Sendable {
        case unavailable
        case forcedOff
        case toggleable
    }

    var mode: Mode
    var defaultEnabled: Bool

    static let unavailable = ModelThinkingConfiguration(mode: .unavailable, defaultEnabled: false)
    static let forcedOff = ModelThinkingConfiguration(mode: .forcedOff, defaultEnabled: false)
    static let toggleableOff = ModelThinkingConfiguration(mode: .toggleable, defaultEnabled: false)

    var supportsThinking: Bool { mode == .toggleable }

    func effective(requested: Bool) -> Bool {
        supportsThinking && requested
    }
}

/// 文本 tokenize 时是否允许 tokenizer 自动补充 BOS。
/// `templateManaged` 表示模板正文已经包含起始标记（如 LFM3 的 bos_token、SmolVLM2 的 `<|im_start|>`），
/// 此时必须关闭自动 BOS，避免重复。
enum ModelBOSPolicy: String, Codable, Hashable, Sendable {
    case tokenizerDefault = "tokenizer-default"
    case disabled
    case templateManaged = "template-managed"

    var allowsTokenizerBOS: Bool { self == .tokenizerDefault }
}

/// 模型采样参数。`temperature <= 0` 表示 greedy；`topK == 0` / `topP == 1` 表示关闭对应过滤。
struct ModelSamplingConfiguration: Codable, Hashable, Sendable {
    var temperature: Float
    var topK: Int
    var topP: Float
    var minP: Float
    var repeatPenalty: Float
    var repeatLastN: Int

    /// 无模型专属采样元数据时的保守默认值（与历史 shim 行为一致）。
    static let balanced = ModelSamplingConfiguration(
        temperature: 0.7,
        topK: 100,
        topP: 0.95,
        minP: 0,
        repeatPenalty: 1.03,
        repeatLastN: 64
    )
}

/// llama.cpp 上下文分配参数与默认输出预算。
struct ModelContextConfiguration: Codable, Hashable, Sendable {
    var contextLength: Int
    var batchSize: Int
    var microBatchSize: Int
    var defaultMaxOutputTokens: Int
    var imageMaxTokens: Int

    init(
        contextLength: Int,
        batchSize: Int,
        microBatchSize: Int,
        defaultMaxOutputTokens: Int,
        imageMaxTokens: Int = 0
    ) {
        self.contextLength = contextLength
        self.batchSize = batchSize
        self.microBatchSize = microBatchSize
        self.defaultMaxOutputTokens = defaultMaxOutputTokens
        self.imageMaxTokens = imageMaxTokens
    }

    private enum CodingKeys: String, CodingKey {
        case contextLength, batchSize, microBatchSize, defaultMaxOutputTokens, imageMaxTokens
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        contextLength = try container.decode(Int.self, forKey: .contextLength)
        batchSize = try container.decode(Int.self, forKey: .batchSize)
        microBatchSize = try container.decode(Int.self, forKey: .microBatchSize)
        defaultMaxOutputTokens = try container.decode(Int.self, forKey: .defaultMaxOutputTokens)
        imageMaxTokens = try container.decodeIfPresent(Int.self, forKey: .imageMaxTokens) ?? 0
    }

    static let standard = ModelContextConfiguration(
        contextLength: 4096,
        batchSize: 4096,
        microBatchSize: 512,
        defaultMaxOutputTokens: 512,
        imageMaxTokens: 0
    )
}

/// 加载后对 GGUF 内嵌 chat template 做形态校验的期望元数据。
/// 校验失败仅告警，不阻断加载：内置下载地址跟 `main/master` 浮动，远端模板漂移需要显式诊断。
struct ModelTemplateValidationMetadata: Codable, Hashable, Sendable {
    var architecture: String
    var expectedLength: Int
    var requiredMarkers: [String]

    static let unvalidated = ModelTemplateValidationMetadata(
        architecture: "",
        expectedLength: 0,
        requiredMarkers: []
    )
}

/// 模型组中的一个文件（下载单元）
struct ModelFile: Codable, Hashable, Sendable, Identifiable {
    var name: String
    var url: String
    var bytes: Int64
    var sha256: String?
    var role: Role

    var id: String { name }

    enum Role: String, Codable, Sendable {
        case llm        // 语言模型主体
        case mmproj     // 视觉投影层（多模态必需）
        case other
    }
}

/// 一个可下载的离线模型（由多个文件组成）
struct ModelDescriptor: Codable, Hashable, Sendable, Identifiable {
    var id: String
    var displayName: String
    var detail: String
    var capability: ModelCapability
    var minRAMBytes: Int64
    var priority: Int
    var license: String
    var files: [ModelFile]
    var isCandidate: Bool
    var templateFamily: ModelTemplateFamily
    var thinking: ModelThinkingConfiguration
    var bosPolicy: ModelBOSPolicy
    var sampling: ModelSamplingConfiguration
    var context: ModelContextConfiguration
    var templateValidation: ModelTemplateValidationMetadata

    init(
        id: String,
        displayName: String,
        detail: String,
        capability: ModelCapability,
        minRAMBytes: Int64,
        priority: Int,
        license: String,
        files: [ModelFile],
        isCandidate: Bool = false,
        templateFamily: ModelTemplateFamily = .miniCPMV46ChatML,
        thinking: ModelThinkingConfiguration = .toggleableOff,
        bosPolicy: ModelBOSPolicy = .tokenizerDefault,
        sampling: ModelSamplingConfiguration = .balanced,
        context: ModelContextConfiguration = .standard,
        templateValidation: ModelTemplateValidationMetadata = .unvalidated
    ) {
        self.id = id
        self.displayName = displayName
        self.detail = detail
        self.capability = capability
        self.minRAMBytes = minRAMBytes
        self.priority = priority
        self.license = license
        self.files = files
        self.isCandidate = isCandidate
        self.templateFamily = templateFamily
        self.thinking = thinking
        self.bosPolicy = bosPolicy
        self.sampling = sampling
        self.context = context
        self.templateValidation = templateValidation
    }

    private enum CodingKeys: String, CodingKey {
        case id, displayName, detail, capability, minRAMBytes, priority, license, files, isCandidate
        case templateFamily, thinking, bosPolicy, sampling, context, templateValidation
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        displayName = try container.decode(String.self, forKey: .displayName)
        detail = try container.decode(String.self, forKey: .detail)
        capability = try container.decode(ModelCapability.self, forKey: .capability)
        minRAMBytes = try container.decode(Int64.self, forKey: .minRAMBytes)
        priority = try container.decode(Int.self, forKey: .priority)
        license = try container.decode(String.self, forKey: .license)
        files = try container.decode([ModelFile].self, forKey: .files)
        isCandidate = try container.decodeIfPresent(Bool.self, forKey: .isCandidate) ?? false

        // 兼容旧 JSON：新字段全部允许缺省，回落到历史 ChatML + tokenizer 默认 BOS 行为。
        templateFamily = try container.decodeIfPresent(ModelTemplateFamily.self, forKey: .templateFamily)
            ?? .miniCPMV46ChatML
        thinking = try container.decodeIfPresent(ModelThinkingConfiguration.self, forKey: .thinking)
            ?? .toggleableOff
        bosPolicy = try container.decodeIfPresent(ModelBOSPolicy.self, forKey: .bosPolicy)
            ?? .tokenizerDefault
        sampling = try container.decodeIfPresent(ModelSamplingConfiguration.self, forKey: .sampling)
            ?? .balanced
        context = try container.decodeIfPresent(ModelContextConfiguration.self, forKey: .context)
            ?? .standard
        templateValidation = try container.decodeIfPresent(
            ModelTemplateValidationMetadata.self,
            forKey: .templateValidation
        ) ?? .unvalidated
    }

    var totalBytes: Int64 { files.reduce(0) { $0 + $1.bytes } }
    var isVision: Bool { capability == .vision }

    func fileURL(in root: URL) -> URL { root.appendingPathComponent(id) }
}

enum ModelCatalog {
    static var modelsRoot: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Models", isDirectory: true)
    }

    /// 与端侧引擎保持同一套设备内存门槛判断。
    static var deviceMemoryBytes: Int64 {
        Int64(ProcessInfo.processInfo.physicalMemory)
    }

    /// `minRAMBytes` 表示系统上报的 physicalMemory 门槛，而不是设备名义内存。
    /// 例如 6 GB 手机还会扣除硬件、内核和系统预留，不能直接拿完整 6 GiB 或更高值比较。
    static func isCompatible(_ model: ModelDescriptor, reportedMemoryBytes: Int64) -> Bool {
        reportedMemoryBytes >= model.minRAMBytes
    }

    static func isCompatibleWithThisDevice(_ model: ModelDescriptor) -> Bool {
        isCompatible(model, reportedMemoryBytes: deviceMemoryBytes)
    }

    /// ModelScope 镜像基址（国内可达）
    static let msBase = "https://modelscope.cn/models"

    /// 内置模型清单（按优先级）
    static let builtin: [ModelDescriptor] = [
        qwen35_2b, visionPsy2_850M, minicpmV47, minicpmV46, lfm3VL2B, smolVLM2_500M,
        qwen3_1_7b,
    ].sorted { lhs, rhs in
        if lhs.isCandidate != rhs.isCandidate {
            return !lhs.isCandidate
        }
        return lhs.priority < rhs.priority
    }

    // MARK: 🧪 候选：Qwen3.5-2B（原生视觉 + 文字 Agent，待 iPhone 14 Pro 真机验证）
    // 固定 ModelScope 镜像 commit 与 SHA-256；视觉投影使用与主模型同源的 F16 文件。
    static let qwen35_2b = ModelDescriptor(
        id: "qwen3.5-2b-q4km",
        displayName: "Qwen3.5-2B",
        detail: "全能候选：截图、文字记账与查账，待真机验证",
        capability: .vision,
        minRAMBytes: 5 * 1024 * 1024 * 1024,
        priority: 0,
        license: "Apache-2.0",
        files: [
            ModelFile(
                name: "Qwen3.5-2B-Q4_K_M.gguf",
                url: "https://modelscope.cn/models/unsloth/Qwen3.5-2B-GGUF/resolve/90057e31161eb95cc0bc1413c4f53b44de9b49c8/Qwen3.5-2B-Q4_K_M.gguf",
                bytes: 1_280_835_840,
                sha256: "aaf42c8b7c3cab2bf3d69c355048d4a0ee9973d48f16c731c0520ee914699223",
                role: .llm
            ),
            ModelFile(
                name: "mmproj-F16.gguf",
                url: "https://modelscope.cn/models/unsloth/Qwen3.5-2B-GGUF/resolve/90057e31161eb95cc0bc1413c4f53b44de9b49c8/mmproj-F16.gguf",
                bytes: 668_227_264,
                sha256: "7035e9cb8d7c6a9681d07eef9a364783e86ea4cd73faab2eabb4f43a101830c7",
                role: .mmproj
            ),
        ],
        isCandidate: true,
        templateFamily: .qwen35ChatML,
        thinking: .toggleableOff,
        bosPolicy: .disabled,
        sampling: ModelSamplingConfiguration(
            temperature: 0.2,
            topK: 20,
            topP: 0.8,
            minP: 0,
            repeatPenalty: 1.0,
            repeatLastN: 64
        ),
        context: ModelContextConfiguration(
            contextLength: 8192,
            batchSize: 4096,
            microBatchSize: 512,
            defaultMaxOutputTokens: 2048,
            imageMaxTokens: 2560
        ),
        templateValidation: ModelTemplateValidationMetadata(
            architecture: "qwen35",
            expectedLength: 7816,
            requiredMarkers: [
                "enable_thinking",
                "<|vision_start|><|image_pad|><|vision_end|>",
                "<|im_start|>assistant",
                "<tool_call>",
            ]
        )
    )

    // MARK: 🧠 文字 Agent：Qwen3-1.7B（text 模型 —— 不喂图，专做文字规划/工具调用）
    // 官方 HF Qwen/Qwen3-1.7B-GGUF（Apache-2.0），固定 commit 与 SHA-256。纯文本 → 无 mmproj。
    // 用途：文字 Agent 工具调用主力；与 MiniCPM-V 做对比评测。
    static let qwen3_1_7b = ModelDescriptor(
        id: "qwen3-1.7b-q8",
        displayName: "Qwen3-1.7B",
        detail: "适合文字问答与记账指令，不支持图片",
        capability: .text,
        minRAMBytes: 3 * 1024 * 1024 * 1024,
        priority: 5,
        license: "Apache-2.0",
        files: [
            ModelFile(
                name: "Qwen3-1.7B-Q8_0.gguf",
                url: "\(msBase)/Qwen/Qwen3-1.7B-GGUF/resolve/dc80e1956e7551cd4aa5309c914e767b69188639/Qwen3-1.7B-Q8_0.gguf",
                bytes: 1_834_426_016,
                sha256: "061b54daade076b5d3362dac252678d17da8c68f07560be70818cace6590cb1a",
                role: .llm
            ),
        ],
        templateFamily: .qwen3ChatML,
        thinking: .toggleableOff,
        bosPolicy: .disabled,
        sampling: .balanced,
        context: .standard,
        templateValidation: ModelTemplateValidationMetadata(
            architecture: "qwen3",
            expectedLength: 4100,
            requiredMarkers: ["enable_thinking", "<|im_start|>assistant", "add_generation_prompt"]
        )
    )

    // MARK: 🌟 首推：VisionPsy2-850M（~578MB 极致轻量，Qwen3.5+Qwen3-VL 架构，性价比最高）
    // 架构 = Qwen3.5 hybrid LM + Qwen3-VL 式视觉编码器 → llama.cpp PROJECTOR_TYPE_QWEN3VL，原生支持。
    // 推荐组合（README 官方建议最佳性价比）：q4_k_m-imat(464MB) + mmproj-q8(114MB) ≈ 578MB。
    static let visionPsy2_850M = ModelDescriptor(
        id: "visionpsy2-850m-q4km",
        displayName: "VisionPsy2-850M",
        detail: "轻量级视觉模型，响应快、占用低",
        capability: .vision,
        minRAMBytes: 3 * 1024 * 1024 * 1024,
        priority: 0,
        license: "Apache-2.0",
        files: [
            ModelFile(
                name: "VisionPsy2-850M-q4_k_m-imat.gguf",
                url: "\(msBase)/qvac/VisionPsy2-850M-GGUF/resolve/c3683b0051e9b5de577980e5acf44c272fd5c0ca/VisionPsy2-850M-q4_k_m-imat.gguf",
                bytes: 463_741_120,
                sha256: "099b4eb34a15721bcc30f0213b8e46de86b2a7a4408b9d3c27cb1770233b4c46",
                role: .llm
            ),
            ModelFile(
                name: "mmproj-VisionPsy2-850M-q8.gguf",
                url: "\(msBase)/qvac/VisionPsy2-850M-GGUF/resolve/d7893d4aa95c3bb6700b4108aa75b96ac631e088/mmproj-VisionPsy2-850M-q8.gguf",
                bytes: 113_564_288,
                sha256: "fb80f1cd24bc14b359cc19e5507bcd27b002b52bf82efe9e2810fed435cbc5d8",
                role: .mmproj
            ),
        ],
        templateFamily: .visionPsy2ChatML,
        thinking: .forcedOff,
        bosPolicy: .disabled,
        sampling: .balanced,
        context: .standard,
        templateValidation: ModelTemplateValidationMetadata(
            architecture: "qwen35",
            expectedLength: 7724,
            requiredMarkers: ["non-thinking model", "<|image_pad|>", "<|im_start|>assistant"]
        )
    )

    // MARK: 🟣 推荐：MiniCPM-V 4.7 1B（最新、支持 canvas 切图，长小票/截图更佳）
    static let minicpmV47 = ModelDescriptor(
        id: "minicpm-v-4.7-1b-q4",
        displayName: "MiniCPM-V 4.7 1B",
        detail: "适合长截图与小票，细节识别更强",
        capability: .vision,
        minRAMBytes: 4 * 1024 * 1024 * 1024,
        priority: 1,
        license: "Apache-2.0",
        files: [
            ModelFile(
                name: "MiniCPM-V-4_7-1B-Q4_K_M.gguf",
                url: "\(msBase)/OpenBMB/MiniCPM-V-4.7-1B-gguf/resolve/09e8653c42269381b9c5a3921dac6ec72585e230/MiniCPM-V-4_7-1B-Q4_K_M.gguf",
                bytes: 672_003_680,
                sha256: "f18f594747e5317ab490cff9c06339c9cfb89acbe2f02ebc48a4e167bc23576d",
                role: .llm
            ),
            ModelFile(
                name: "mmproj-model-f16-4x.gguf",
                url: "\(msBase)/OpenBMB/MiniCPM-V-4.7-1B-gguf/resolve/bfd6b90719282dd3d14f9c53fc75d3ee6082e757/mmproj-model-f16-4x.gguf",
                bytes: 901_033_888,
                sha256: "1e0ab439877e6896ded59ff24cdd242fdffb236394f6fc4a5b019cbd60bb5f4a",
                role: .mmproj
            ),
        ],
        templateFamily: .miniCPMV47ChatML,
        thinking: .forcedOff,
        bosPolicy: .disabled,
        sampling: .balanced,
        context: .standard,
        templateValidation: ModelTemplateValidationMetadata(
            architecture: "qwen35",
            expectedLength: 7249,
            requiredMarkers: ["thinking hard-disabled", "<|image_pad|>", "<|im_start|>assistant"]
        )
    )

    // MARK: 🟣 稳健：MiniCPM-V 4.6（1.3B，OCR/图表/截图问答强，中文票据佳）
    static let minicpmV46 = ModelDescriptor(
        id: "minicpm-v-4.6-q4km",
        displayName: "MiniCPM-V 4.6",
        detail: "中文票据识别稳定，适合日常账单",
        capability: .vision,
        minRAMBytes: 4 * 1024 * 1024 * 1024,
        priority: 2,
        license: "Apache-2.0",
        files: [
            ModelFile(
                name: "MiniCPM-V-4_6-Q4_K_M.gguf",
                url: "\(msBase)/OpenBMB/MiniCPM-V-4.6-gguf/resolve/06dd57c30da9e88125f28e36b690b0592361a6cc/MiniCPM-V-4_6-Q4_K_M.gguf",
                bytes: 529_101_504,
                sha256: "6b0c74962c44bc6bf4b655b9b02c13eda9d5a0491543ae976d1ac18e4b7892e2",
                role: .llm
            ),
            ModelFile(
                name: "mmproj-model-f16.gguf",
                url: "\(msBase)/OpenBMB/MiniCPM-V-4.6-gguf/resolve/06dd57c30da9e88125f28e36b690b0592361a6cc/mmproj-model-f16.gguf",
                bytes: 1_108_746_944,
                sha256: "ca931d861d0801d9003e50697cd764721a334107c0e0415a51168ee1938462de",
                role: .mmproj
            ),
        ],
        templateFamily: .miniCPMV46ChatML,
        thinking: .toggleableOff,
        bosPolicy: .disabled,
        sampling: ModelSamplingConfiguration(
            temperature: 0.7,
            topK: 0,
            topP: 1.0,
            minP: 0,
            repeatPenalty: 1.0,
            repeatLastN: 64
        ),
        context: .standard,
        templateValidation: ModelTemplateValidationMetadata(
            architecture: "qwen35",
            expectedLength: 7301,
            requiredMarkers: ["enable_thinking", "<|image_pad|>", "<|im_start|>assistant"]
        )
    )

    // MARK: 💧 均衡：LFM3-VL-2B（llama.cpp 最原生，PROJECTOR_TYPE_LFM3VL；体积更小）
    static let lfm3VL2B = ModelDescriptor(
        id: "lfm3-vl-2b-q4",
        displayName: "LFM3-VL 2B",
        detail: "体积与速度均衡，识别更稳定",
        capability: .vision,
        minRAMBytes: 4 * 1024 * 1024 * 1024,
        priority: 3,
        license: "LFM Open License",
        files: [
            ModelFile(
                name: "LFM3-VL-2B-Q4_K_M.gguf",
                url: "\(msBase)/LiquidAI/LFM3-VL-2B-GGUF/resolve/5b7a1ef011a0ffd6c1fb2a14c60a38722a22cfd9/LFM3-VL-2B-Q4_K_M.gguf",
                bytes: 1_099_627_808,
                sha256: "56dac2e192ff0d9ab8507f4f1aeb4aed0463449bbbefaac79497f041c95f21eb",
                role: .llm
            ),
            ModelFile(
                name: "mmproj-LFM3-VL-2B-Q8_0.gguf",
                url: "\(msBase)/LiquidAI/LFM3-VL-2B-GGUF/resolve/ab7d18d9d4c44433d32a525284cdb28dca6e6b4d/mmproj-LFM3-VL-2B-Q8_0.gguf",
                bytes: 203_031_872,
                sha256: "c5c5b58d544a18da919172d2d0368090ea1a4a351b6feb7f8a326a264a5918ab",
                role: .mmproj
            ),
        ],
        templateFamily: .lfm3,
        thinking: .toggleableOff,
        bosPolicy: .templateManaged,
        sampling: ModelSamplingConfiguration(
            temperature: 0.1,
            topK: 50,
            topP: 1.0,
            minP: 0,
            repeatPenalty: 1.1,
            repeatLastN: 64
        ),
        context: .standard,
        templateValidation: ModelTemplateValidationMetadata(
            architecture: "lfm3",
            expectedLength: 12129,
            requiredMarkers: ["preserve_thinking", "<|im_start|>assistant", "<think></think>"]
        )
    )

    // MARK: 🤗 兜底：SmolVLM2-500M（最小 0.55GB，老机型；IDEFICS3 架构）
    static let smolVLM2_500M = ModelDescriptor(
        id: "smolvlm2-500m-q8",
        displayName: "SmolVLM2-500M",
        detail: "体积小、占用低，适合内存较少的设备",
        capability: .vision,
        minRAMBytes: 2 * 1024 * 1024 * 1024,
        priority: 4,
        license: "Apache-2.0",
        files: [
            ModelFile(
                name: "SmolVLM2-500M-Video-Instruct-Q8_0.gguf",
                url: "\(msBase)/ggml-org/SmolVLM2-500M-Video-Instruct-GGUF/resolve/8255ec7585db32c7bab467b3f532bdc29ff6fbf4/SmolVLM2-500M-Video-Instruct-Q8_0.gguf",
                bytes: 436_808_704,
                sha256: "6f67b8036b2469fcd71728702720c6b51aebd759b78137a8120733b4d66438bc",
                role: .llm
            ),
            ModelFile(
                name: "mmproj-SmolVLM2-500M-Video-Instruct-Q8_0.gguf",
                url: "\(msBase)/ggml-org/SmolVLM2-500M-Video-Instruct-GGUF/resolve/17d4591735a30b75c4b8ef2e340fa1abab39d521/mmproj-SmolVLM2-500M-Video-Instruct-Q8_0.gguf",
                bytes: 108_785_184,
                sha256: "921dc7e259f308e5b027111fa185efcbf33db13f6e35749ddf7f5cdb60ef520b",
                role: .mmproj
            ),
        ],
        templateFamily: .smolVLM2,
        thinking: .unavailable,
        bosPolicy: .templateManaged,
        sampling: .balanced,
        context: .standard,
        templateValidation: ModelTemplateValidationMetadata(
            architecture: "llama",
            expectedLength: 403,
            requiredMarkers: ["<|im_start|>", "<end_of_utterance>", "Assistant:"]
        )
    )

    static func model(_ id: String?) -> ModelDescriptor? {
        guard let id else { return nil }
        return builtin.first { $0.id == id }
    }

    static func localDirectory(for model: ModelDescriptor) -> URL {
        modelsRoot.appendingPathComponent(model.id, isDirectory: true)
    }
}
