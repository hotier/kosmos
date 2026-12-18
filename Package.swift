// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "MoneyNote",
    platforms: [
        .iOS("26.0"),
        .macOS(.v14),
    ],
    products: [
        // An xtool project should contain exactly one library product,
        // representing the main app.
        .library(
            name: "MoneyNote",
            targets: ["MoneyNote"]
        ),
    ],
    targets: [
        // 预编译 llama.cpp（官方 release 每版附带 xcframework，含 Metal）。
        // —— 换版本只改 url / checksum；checksum 必须去对应 release 资产页核对后替换。
        .binaryTarget(
            name: "LlamaFramework",
            url: "https://github.com/ggml-org/llama.cpp/releases/download/b12647/llama-b12647-xcframework.zip",
            checksum: "71ba87aa8f0a81d2628e6d2e81df154b51fd32f900e87a0ea33694d1e1af3b59"
        ),

        // MNShim：纯 C 封装 llama.cpp + mtmd（Sources/llama/mn_shim.cpp）。
        // module.modulemap 里声明的模块名仍是 "llama"，故 Swift 侧写 `import llama`。
        // 依赖 LlamaFramework 来解析 llama_* / mtmd_* 符号。
        .target(
            name: "MNShim",
            dependencies: [
                .target(name: "LlamaFramework"),
            ],
            path: "Sources/llama",
            sources: ["mn_shim.cpp"],
            publicHeadersPath: "include",
            cxxSettings: [
                .unsafeFlags(["-std=c++17"]),
                .headerSearchPath("include"),
            ]
        ),

        .target(
            name: "MoneyNote",
            dependencies: ["MNShim", "MNDownloadResumeBridge"]
        ),

        .target(
            name: "MNDownloadResumeBridge",
            path: "Sources/MNDownloadResumeBridge",
            publicHeadersPath: "include",
            cSettings: [
                .unsafeFlags(["-fobjc-arc"]),
            ]
        ),
    ]
)
