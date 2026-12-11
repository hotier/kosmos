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

/// llama.cpp C API 的 Swift 封装（opaque mn_ctx*）
final class LlamaBridge: @unchecked Sendable {
    static let shared = LlamaBridge()

    /// 是否已成功加载模型（mn_ctx 就绪）
    private(set) var isLoaded = false
    /// framework 二进制是否链接进进程（mn_shim 符号可用）
    private(set) var isLinked = true

    /// 当前持有的上下文句柄（OpaquePointer == mn_ctx*）
    private var ctx: OpaquePointer?
    /// 当前已加载的模型路径，换模型时重载
    private var loadedModelPath: String?
    private var loadedMmprojPath: String?

    private init() {}

    // MARK: - 加载 / 释放

    /// 按需加载模型（同路径复用，换路径重载）。返回是否就绪。
    @discardableResult
    func ensureLoaded(modelPath: String, mmprojPath: String?) -> Bool {
        if isLoaded, loadedModelPath == modelPath, loadedMmprojPath == mmprojPath {
            return true
        }
        // 换模型先释放旧的
        unload()

        let threads = Int32(max(2, min(8, ProcessInfo.processInfo.activeProcessorCount - 1)))
        let handle: OpaquePointer? = modelPath.withCString { mp in
            if let mm = mmprojPath, !mm.isEmpty {
                return mm.withCString { mmp in mn_load(mp, mmp, threads) }
            } else {
                return mn_load(mp, nil, threads)
            }
        }
        guard let handle else {
            isLoaded = false
            return false
        }
        ctx = handle
        loadedModelPath = modelPath
        loadedMmprojPath = mmprojPath
        isLoaded = true
        let vision = mn_support_vision(handle) != 0
        diagLog("LlamaBridge", "mn_load ok model=\(modelPath) vision=\(vision) threads=\(threads)")
        return true
    }

    func unload() {
        if let ctx {
            mn_free(ctx)
            diagLog("LlamaBridge", "mn_free \(loadedModelPath ?? "")")
        }
        ctx = nil
        isLoaded = false
        loadedModelPath = nil
        loadedMmprojPath = nil
    }

    // MARK: - 文本推理

    /// 文本生成。返回 nil 表示未就绪/失败，由上层降级。
    func generate(prompt: String, modelPath: String, mmprojPath: String?,
                  maxTokens: Int = 128, temperature: Float = 0.2) -> String? {
        guard ensureLoaded(modelPath: modelPath, mmprojPath: mmprojPath), let ctx else { return nil }

        let cap = 64 * 1024
        var buf = [CChar](repeating: 0, count: cap)
        let n: Int32 = prompt.withCString { p in
            buf.withUnsafeMutableBufferPointer { bp in
                mn_gen_text(ctx, p, bp.baseAddress, Int32(cap), Int32(maxTokens), temperature)
            }
        }
        guard n > 0 else { return nil }
        return String(cString: buf)
    }

    // MARK: - 图文推理（视觉模型）

    func generate(prompt: String, image: UIImage, modelPath: String, mmprojPath: String,
                  maxTokens: Int = 128, temperature: Float = 0.2) -> String? {
        guard ensureLoaded(modelPath: modelPath, mmprojPath: mmprojPath), let ctx else { return nil }
        if mn_support_vision(ctx) == 0 { return nil }

        // 预缩放到最长边 1024（控制视觉 token 数）
        let prepared = ImagePreprocess.normalized(image)
        guard let rgb = RGB888Buffer(from: prepared) else { return nil }

        let cap = 64 * 1024
        var buf = [CChar](repeating: 0, count: cap)
        let n: Int32 = prompt.withCString { p in
            rgb.bytes.withUnsafeBufferPointer { rp in
                buf.withUnsafeMutableBufferPointer { bp in
                    mn_gen_image(ctx, p, rp.baseAddress, Int32(rgb.width), Int32(rgb.height),
                                  bp.baseAddress, Int32(cap), Int32(maxTokens), temperature)
                }
            }
        }
        guard n > 0 else { return nil }
        return String(cString: buf)
    }
}

// MARK: - 图像预处理

enum ImagePreprocess {
    /// 缩放到最长边不超过 maxEdge，返回 RGB（供视觉编码）
    /// 896 兼顾准确率与速度：太小(576)会读不清小字金额，太大(1024)编码慢
    static func normalized(_ image: UIImage, maxEdge: CGFloat = 896) -> UIImage {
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
