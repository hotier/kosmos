# 端侧离线 AI 真推理 — 集成说明（llama.xcframework 路线）

## 架构（当前实现）

```
Swift (LlamaBridge / MiniCPMVEngine)
   │  import llama   ← module.modulemap 暴露 mn_shim.h
   ▼
MNShim  (Sources/llama/mn_shim.cpp)     ← 纯 C 封装 llama.cpp + mtmd
   │  链接 llama_* / mtmd_* 符号
   ▼
LlamaFramework (binaryTarget)           ← 官方 llama.xcframework (b12647)，动态库
   │  真机 Metal 全量 offload / 模拟器 CPU 兜底
   ▼
模型权重 (用户下载到 Application Support/Models，不进安装包)
```

- **Swift 只依赖 `mn_*` C 接口**（mn_load / mn_gen_text / mn_gen_image / mn_free / mn_support_vision），
  llama.cpp 版本 API 差异全由 `mn_shim.cpp` 吸收。
- **推理引擎（llama.framework，13MB）随 App 链接**；**模型权重绝不打包**，由用户在「设置→离线模型」手动下载。
- **降级链**：MiniCPM-V（离线小模型）→ 系统模型（Foundation Models）→ 规则引擎。框架缺失/模型未下照样兜底。

## 关键配置

### Package.swift
- `LlamaFramework`：`.binaryTarget` 远程拉取官方 xcframework。
  - `url` 与 `checksum` 必须匹配同一 release。当前锁定 **b12647**（≥ b9049，支持 mtmd / MiniCPM-V 4.6）。
  - checksum 是「下载 zip 的 SHA256」。换版本务必重新核对，否则 SwiftPM 拒绝拉取。
- `MNShim`：`sources: ["mn_shim.cpp"]`，`publicHeadersPath:"include"`，依赖 `LlamaFramework`。
- `MoneyNote`：依赖 `MNShim`。

### publicHeadersPath = include 的目录内容
- `include/mn_shim.h`：纯 C 接口声明
- `include/module.modulemap`：`module llama { header "mn_shim.h" }`
- `include/llama.h`, `ggml*.h`, `mtmd*.h`：供 mn_shim.cpp 编译用的头（版本需与 framework 匹配）

## 构建（scripts/build_wsl.sh）

1. `xtool dev build`  → 编译 Swift + MNShim，链接 llama_*/mtmd_*（来自 framework）
2. **自动嵌入** framework：`.build/out/Products/Debug-iphoneos/llama.framework`
   → 拷到 `xtool/MoneyNote.app/Frameworks/`（否则运行时 dyld 找不到）
3. 打包 `MoneyNote.ipa`

> 主二进制 LC_LOAD_DYLIB 含 `@rpath/llama.framework/llama`；rpath 含 `@executable_path/Frameworks`。
> 因此 framework 必须位于 `.app/Frameworks/llama.framework`。

## 换模型 / 换版本
- 换 llama.cpp 版本：改 `Package.swift` 的 `url`(bXXX) + 重算 `checksum`，并确保 ≥ b9049。
- 换量化/模型：改 `ModelCatalog.swift` 的 url/sha256/bytes（模型仍是运行期下载，非打包）。

## 已知限制 / 待真机验证
- 本环境（WSL）只能编译 + 静态验证：已确认 `_mn_*` 被主二进制真实调用、framework 导出 `_mtmd_init_from_file/_mtmd_tokenize/_llama_decode` 齐全、二进制动态依赖 llama.framework。
- **首次真机跑**是最终验证点：看日志确认走了 Metal、首 token 延迟正常、截图识别返回可信 JSON。
- `mn_generate_loop` 的采样/解码基于 b12647 的 C API；若换大版本需同步修正 API 调用。
- 图像预处理：`ImagePreprocess.rgbBytes` 输出 RGB888（行序已翻转符合 mtmd 期望），尺寸≤768 兼顾速度与精度。

## 旧方案存档
`scripts/build_llama_ios.sh` 是早前「Ubuntu clang 交叉编译 libllama.a」的实验脚本，已不使用（xcframework 路线取代），仅留档。
