import Foundation

// MARK: - 离线模型清单
//
// 设计要点：
// - 离线模型「绝不打包进安装包」，由用户在 设置 → AI 记账 中手动下载。
// - 只保留「视觉多模态」模型（截图理解记账 + 文字）。全部 GGUF，走同一套
//   llama.cpp + mtmd 运行时（b12647 原生支持 MINICPMV4_6/4_7、LFM3VL、IDEFICS3 等）。
// - 按「性能 / 内存占用」划分推荐优先级（priority 越小越优先）。
// - 全部下载体积 < 2GB（以下 bytes 取自 ModelScope 魔搭实测文件大小）。
// - 下载源用 ModelScope 镜像（国内可达）；正式分发可换自建 CDN。
//
// 体积参考（LLM 主体 + mmproj 视觉层，均已实测）：
//   MiniCPM-V 4.7-1B : Q4_K_M 672MB + mmproj-f16-4x 901MB ≈ 1.57GB
//   MiniCPM-V 4.6    : Q4_K_M 529MB + mmproj-f16 1109MB ≈ 1.64GB
//   LFM3-VL-2B       : Q4_K_M 1100MB + mmproj-Q8 203MB ≈ 1.30GB
//   SmolVLM2-500M    : Q8_0 437MB + mmproj-Q8 109MB ≈ 0.55GB

/// 模型能力（均视觉；保留类型以便未来扩展）
enum ModelCapability: String, Codable, Sendable {
    case vision   // 视觉多模态：可喂图（截图理解记账）+ 文字

    var label: String {
        switch self {
        case .vision: return "视觉理解（截图+文字）"
        }
    }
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

    var totalBytes: Int64 { files.reduce(0) { $0 + $1.bytes } }
    var isVision: Bool { capability == .vision }

    func fileURL(in root: URL) -> URL { root.appendingPathComponent(id) }
}

enum ModelCatalog {
    static var modelsRoot: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Models", isDirectory: true)
    }

    /// ModelScope 镜像基址（国内可达）
    static let msBase = "https://modelscope.cn/models"

    /// 内置模型清单（按优先级；全部视觉、GGUF、体积 <2GB）
    static let builtin: [ModelDescriptor] = [
        visionPsy2_850M, minicpmV47, minicpmV46, lfm3VL2B, smolVLM2_500M,
    ].sorted { $0.priority < $1.priority }

    // MARK: 🌟 首推：VisionPsy2-850M（~578MB 极致轻量，Qwen3.5+Qwen3-VL 架构，性价比最高）
    // 架构 = Qwen3.5 hybrid LM + Qwen3-VL 式视觉编码器 → llama.cpp PROJECTOR_TYPE_QWEN3VL，原生支持。
    // 推荐组合（README 官方建议最佳性价比）：q4_k_m-imat(464MB) + mmproj-q8(114MB) ≈ 578MB。
    static let visionPsy2_850M = ModelDescriptor(
        id: "visionpsy2-850m-q4km",
        displayName: "VisionPsy2-850M",
        detail: "极致轻量的视觉多模态模型，性价比最高",
        capability: .vision,
        minRAMBytes: 3 * 1024 * 1024 * 1024,
        priority: 0,
        license: "Apache-2.0",
        files: [
            ModelFile(
                name: "VisionPsy2-850M-q4_k_m-imat.gguf",
                url: "\(msBase)/qvac/VisionPsy2-850M-GGUF/resolve/master/VisionPsy2-850M-q4_k_m-imat.gguf",
                bytes: 463_700_000,
                sha256: nil,
                role: .llm
            ),
            ModelFile(
                name: "mmproj-VisionPsy2-850M-q8.gguf",
                url: "\(msBase)/qvac/VisionPsy2-850M-GGUF/resolve/master/mmproj-VisionPsy2-850M-q8.gguf",
                bytes: 113_600_000,
                sha256: nil,
                role: .mmproj
            ),
        ]
    )

    // MARK: 🟣 推荐：MiniCPM-V 4.7 1B（最新、支持 canvas 切图，长小票/截图更佳）
    static let minicpmV47 = ModelDescriptor(
        id: "minicpm-v-4.7-1b-q4",
        displayName: "MiniCPM-V 4.7 1B",
        detail: "最新版，支持长截图切图，小票识别更强",
        capability: .vision,
        minRAMBytes: 4 * 1024 * 1024 * 1024,
        priority: 1,
        license: "Apache-2.0",
        files: [
            ModelFile(
                name: "MiniCPM-V-4_7-1B-Q4_K_M.gguf",
                url: "\(msBase)/OpenBMB/MiniCPM-V-4.7-1B-gguf/resolve/master/MiniCPM-V-4_7-1B-Q4_K_M.gguf",
                bytes: 672_000_000,
                sha256: nil,
                role: .llm
            ),
            ModelFile(
                name: "mmproj-model-f16-4x.gguf",
                url: "\(msBase)/OpenBMB/MiniCPM-V-4.7-1B-gguf/resolve/master/mmproj-model-f16-4x.gguf",
                bytes: 901_000_000,
                sha256: nil,
                role: .mmproj
            ),
        ]
    )

    // MARK: 🟣 稳健：MiniCPM-V 4.6（1.3B，OCR/图表/截图问答强，中文票据佳）
    static let minicpmV46 = ModelDescriptor(
        id: "minicpm-v-4.6-q4km",
        displayName: "MiniCPM-V 4.6",
        detail: "中文与票据 OCR 识别最好",
        capability: .vision,
        minRAMBytes: 4 * 1024 * 1024 * 1024,
        priority: 2,
        license: "Apache-2.0",
        files: [
            ModelFile(
                name: "MiniCPM-V-4_6-Q4_K_M.gguf",
                url: "\(msBase)/OpenBMB/MiniCPM-V-4.6-gguf/resolve/master/MiniCPM-V-4_6-Q4_K_M.gguf",
                bytes: 529_000_000,
                sha256: nil,
                role: .llm
            ),
            ModelFile(
                name: "mmproj-model-f16.gguf",
                url: "\(msBase)/OpenBMB/MiniCPM-V-4.6-gguf/resolve/master/mmproj-model-f16.gguf",
                bytes: 1_109_000_000,
                sha256: nil,
                role: .mmproj
            ),
        ]
    )

    // MARK: 💧 均衡：LFM3-VL-2B（llama.cpp 最原生，PROJECTOR_TYPE_LFM3VL；体积更小）
    static let lfm3VL2B = ModelDescriptor(
        id: "lfm3-vl-2b-q4",
        displayName: "LFM3-VL 2B",
        detail: "llama.cpp 原生支持，稳定均衡",
        capability: .vision,
        minRAMBytes: 4 * 1024 * 1024 * 1024,
        priority: 3,
        license: "LFM Open License",
        files: [
            ModelFile(
                name: "LFM3-VL-2B-Q4_K_M.gguf",
                url: "\(msBase)/LiquidAI/LFM3-VL-2B-GGUF/resolve/master/LFM3-VL-2B-Q4_K_M.gguf",
                bytes: 1_100_000_000,
                sha256: nil,
                role: .llm
            ),
            ModelFile(
                name: "mmproj-LFM3-VL-2B-Q8_0.gguf",
                url: "\(msBase)/LiquidAI/LFM3-VL-2B-GGUF/resolve/master/mmproj-LFM3-VL-2B-Q8_0.gguf",
                bytes: 203_000_000,
                sha256: nil,
                role: .mmproj
            ),
        ]
    )

    // MARK: 🤗 兜底：SmolVLM2-500M（最小 0.55GB，老机型；IDEFICS3 架构）
    static let smolVLM2_500M = ModelDescriptor(
        id: "smolvlm2-500m-q8",
        displayName: "SmolVLM2-500M",
        detail: "体积最小、最省内存，老机型可用",
        capability: .vision,
        minRAMBytes: 2 * 1024 * 1024 * 1024,
        priority: 4,
        license: "Apache-2.0",
        files: [
            ModelFile(
                name: "SmolVLM2-500M-Video-Instruct-Q8_0.gguf",
                url: "\(msBase)/ggml-org/SmolVLM2-500M-Video-Instruct-GGUF/resolve/master/SmolVLM2-500M-Video-Instruct-Q8_0.gguf",
                bytes: 437_000_000,
                sha256: nil,
                role: .llm
            ),
            ModelFile(
                name: "mmproj-SmolVLM2-500M-Video-Instruct-Q8_0.gguf",
                url: "\(msBase)/ggml-org/SmolVLM2-500M-Video-Instruct-GGUF/resolve/master/mmproj-SmolVLM2-500M-Video-Instruct-Q8_0.gguf",
                bytes: 109_000_000,
                sha256: nil,
                role: .mmproj
            ),
        ]
    )

    static func model(_ id: String?) -> ModelDescriptor? {
        guard let id else { return nil }
        return builtin.first { $0.id == id }
    }

    static func localDirectory(for model: ModelDescriptor) -> URL {
        modelsRoot.appendingPathComponent(model.id, isDirectory: true)
    }
}
