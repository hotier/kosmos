import Foundation

enum DiagnosticReportSelfTest {
    struct Result: CustomStringConvertible {
        var passed = 0
        var failed = 0
        var details: [String] = []

        var succeeded: Bool { failed == 0 }

        var description: String {
            "Diagnostic report self-test: \(passed) passed, \(failed) failed"
                + (details.isEmpty ? "" : "\n" + details.joined(separator: "\n"))
        }
    }

    static func run() -> Result {
        var result = Result()
        checkSecretRedaction(&result)
        checkPathAndEncodedDataRedaction(&result)
        checkUserContentOmission(&result)
        checkReportContext(&result)
        checkReportOrderingAndBounds(&result)
        checkJournalMetadata(&result)
        return result
    }

    // MARK: - 密钥与网络信息

    private static func checkSecretRedaction(_ result: inout Result) {
        let redactor = DiagnosticRedactor(
            sensitiveValues: ["UniqueCloudKey_998877", "alice-home-9911"]
        )

        checkRedacted(
            &result,
            name: "Authorization Bearer header is redacted",
            text: redactor.clean(
                "Authorization: Bearer secretBearerToken_42",
                limit: 500
            ),
            forbidden: ["secretBearerToken_42"],
            expected: ["Authorization: [已脱敏]"]
        )
        checkRedacted(
            &result,
            name: "Authorization Basic header is redacted case-insensitively",
            text: redactor.clean(
                "authorization=Basic dXNlcjpwYXNzd29yZA==",
                limit: 500
            ),
            forbidden: ["dXNlcjpwYXNzd29yZA=="],
            expected: ["[已脱敏]"]
        )
        checkRedacted(
            &result,
            name: "API key and client secret headers are redacted",
            text: redactor.clean(
                "X-Api-Key: header-secret-77; cloud_api_key=cloud-secret-88; client_secret=client-secret-99",
                limit: 500
            ),
            forbidden: ["header-secret-77", "cloud-secret-88", "client-secret-99"],
            expected: ["X-Api-Key: [已脱敏]"]
        )
        checkRedacted(
            &result,
            name: "token, password and quoted secret values are redacted",
            text: redactor.clean(
                "token=token-secret-111 password: pass-secret-222 secret='quoted secret 333'",
                limit: 500
            ),
            forbidden: ["token-secret-111", "pass-secret-222", "quoted secret 333"],
            expected: ["secret=[已脱敏]"]
        )
        checkRedacted(
            &result,
            name: "standalone bearer credential adjacent to Chinese is redacted",
            text: redactor.clean(
                "请求Bearer standaloneBearer_444，继续",
                limit: 500
            ),
            forbidden: ["standaloneBearer_444"],
            expected: ["[已脱敏]"]
        )
        checkRedacted(
            &result,
            name: "sk credential adjacent to Chinese is redacted",
            text: redactor.clean(
                "密钥sk-live-secret_555，继续",
                limit: 500
            ),
            forbidden: ["sk-live-secret_555"],
            expected: ["[已脱敏]"]
        )
        checkRedacted(
            &result,
            name: "JWT adjacent to Chinese is redacted",
            text: redactor.clean(
                "令牌eyJabcdefghij.klmnopqrst.uVwxyz1234结束",
                limit: 500
            ),
            forbidden: ["eyJabcdefghij.klmnopqrst.uVwxyz1234"],
            expected: ["[已脱敏]"]
        )
        checkRedacted(
            &result,
            name: "email adjacent to Chinese is redacted",
            text: redactor.clean(
                "邮箱alice.private@example.com，结束",
                limit: 500
            ),
            forbidden: ["alice.private@example.com"],
            expected: ["[邮箱已脱敏]"]
        )
        checkRedacted(
            &result,
            name: "mainland phone numbers with country code or separators are redacted",
            text: redactor.clean(
                "电话+86 138-0013-8000，备用13800138000",
                limit: 500
            ),
            forbidden: ["138-0013-8000", "13800138000"],
            expected: ["[手机号已脱敏]"]
        )
        checkRedacted(
            &result,
            name: "URLs with private query parameters are redacted",
            text: redactor.clean(
                "endpoint=https://api.example.com/v1?token=url-secret-666&user=alice",
                limit: 500
            ),
            forbidden: [
                "api.example.com",
                "url-secret-666",
                "user=alice",
            ],
            expected: ["endpoint=[URL已脱敏]"]
        )
        checkRedacted(
            &result,
            name: "URL adjacent to Chinese is redacted",
            text: redactor.clean(
                "接口https://private.example/v1?token=adjacent-secret-667，结束",
                limit: 500
            ),
            forbidden: ["private.example", "adjacent-secret-667"],
            expected: ["接口[URL已脱敏]"]
        )
        checkRedacted(
            &result,
            name: "explicit sensitive values are redacted at token boundaries",
            text: redactor.clean(
                "owner=UniqueCloudKey_998877 host=alice-home-9911",
                limit: 500
            ),
            forbidden: ["UniqueCloudKey_998877", "alice-home-9911"],
            expected: ["[已脱敏]"]
        )
        pass(
            &result,
            DiagnosticRedactor(sensitiveValues: ["alice"])
                .clean("malice is harmless", limit: 500) == "malice is harmless",
            "sensitive value replacement does not corrupt larger ASCII words"
        )
    }

    // MARK: - 路径、图片与长编码

    private static func checkPathAndEncodedDataRedaction(_ result: inout Result) {
        let redactor = DiagnosticRedactor()

        checkRedacted(
            &result,
            name: "file URLs are redacted",
            text: redactor.clean(
                "file:///Users/alice/Private/secret-receipt.png",
                limit: 500
            ),
            forbidden: ["/Users/alice", "secret-receipt.png"],
            expected: ["[本地文件URL已脱敏]"]
        )
        checkRedacted(
            &result,
            name: "macOS and iOS sandbox paths adjacent to Chinese are redacted",
            text: redactor.clean(
                "模型路径/Users/alice/Library/secret-model.gguf 与 /private/var/mobile/Containers/Data/secret.json",
                limit: 700
            ),
            forbidden: ["/Users/alice", "alice/Library", "secret-model.gguf", "/private/var/mobile"],
            expected: ["[本地路径已脱敏]"]
        )
        checkRedacted(
            &result,
            name: "home, home-relative, temporary and generic POSIX paths are redacted",
            text: redactor.clean(
                "/home/alice/private.txt ~/Documents/secret.pdf /private/tmp/secret.tmp /srv/acme/private/dump.db",
                limit: 700
            ),
            forbidden: ["alice", "private.txt", "secret.pdf", "secret.tmp", "acme/private", "dump.db"],
            expected: ["[本地路径已脱敏]"]
        )
        checkRedacted(
            &result,
            name: "model paths with Application Support spaces stay redacted while preserving trailing fields",
            text: redactor.clean(
                "mn_load ok model=/var/mobile/Containers/Data/Application/UUID/Library/Application Support/Models/vision.gguf vision=true threads=4",
                limit: 700
            ),
            forbidden: [
                "/var/mobile",
                "Containers",
                "Application Support",
                "vision.gguf",
            ],
            expected: ["model=[本地路径已脱敏]", "vision=true threads=4"]
        )
        checkRedacted(
            &result,
            name: "relative model path fragments are redacted",
            text: redactor.clean(
                "generateStream path=Application Support/Models/vision.gguf",
                limit: 500
            ),
            forbidden: ["Application Support", "Models/vision.gguf"],
            expected: ["generateStream path=[本地路径已脱敏]"]
        )
        checkRedacted(
            &result,
            name: "Windows, UNC and quoted paths containing spaces are redacted",
            text: redactor.clean(
                "\"C:\\Users\\alice\\My Documents\\secret receipt.pdf\" C:\\Users\\alice\\secret.txt \\\\fileserver\\share\\private\\secret.txt \"/Users/alice/My Documents/secret receipt.jpg\"",
                limit: 1_000
            ),
            forbidden: [
                "alice",
                "secret receipt.pdf",
                "secret receipt.jpg",
                "fileserver",
                "private\\secret.txt",
            ],
            expected: ["[本地路径已脱敏]"]
        )
        checkRedacted(
            &result,
            name: "data URI image payloads are redacted",
            text: redactor.clean(
                "image=data:image/png;base64,SECRETIMAGEBASE64SECRETIMAGEBASE64SECRETIMAGEBASE64",
                limit: 1_000
            ),
            forbidden: ["SECRETIMAGEBASE64", "data:image/png"],
            expected: ["[图片数据已脱敏]"]
        )

        let encoded = String(repeating: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdef", count: 5)
        checkRedacted(
            &result,
            name: "long unlabelled base64-like payloads are redacted",
            text: redactor.clean("blob=\(encoded)", limit: 1_000),
            forbidden: ["ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefABCDEFGHIJKLMNOPQRSTUVWXYZ"],
            expected: ["blob=[长编码已脱敏]"]
        )
        pass(
            &result,
            !redactor.clean("safe line\nsecond line\r\nthird", limit: 500).contains("\n"),
            "redacted output normalizes line breaks to prevent report-line injection"
        )
    }

    // MARK: - 用户原文与交易内容

    private static func checkUserContentOmission(_ result: inout Result) {
        let redactor = DiagnosticRedactor()
        let cases: [(String, String, String)] = [
            (
                "new transaction log",
                "新增交易 支出 amount=12800分 cat=food note=PRIVATE_NOTE_701",
                "PRIVATE_NOTE_701"
            ),
            (
                "updated transaction log",
                "更新交易 id=tx amount=9900 note=PRIVATE_UPDATE_702",
                "PRIVATE_UPDATE_702"
            ),
            (
                "OCR full text log",
                "OCR 全文(12字):\nPRIVATE_OCR_703 星巴克 38.80",
                "PRIVATE_OCR_703"
            ),
            (
                "model raw output log",
                "原始输出(model, 18字): PRIVATE_RAW_704 商户 星巴克",
                "PRIVATE_RAW_704"
            ),
            (
                "screenshot extraction log",
                "截图提取结果: 金额=38 商户=PRIVATE_MERCHANT_705",
                "PRIVATE_MERCHANT_705"
            ),
            (
                "explicit user prompt log",
                "用户：PRIVATE_QUESTION_706",
                "PRIVATE_QUESTION_706"
            ),
            (
                "assistant question key",
                "AssistantPipeline run question=PRIVATE_AGG_707",
                "PRIVATE_AGG_707"
            ),
            (
                "assistant input text key",
                "AssistantSheet runAgent 入口 text=PRIVATE_TEXT_708",
                "PRIVATE_TEXT_708"
            ),
            (
                "prompt key",
                "prompt: PRIVATE_PROMPT_709",
                "PRIVATE_PROMPT_709"
            ),
            (
                "memo key",
                "memo=PRIVATE_MEMO_710",
                "PRIVATE_MEMO_710"
            ),
            (
                "camel-case merchant name key",
                "merchantName: PRIVATE_MERCHANT_711",
                "PRIVATE_MERCHANT_711"
            ),
            (
                "category key",
                "category=PRIVATE_CATEGORY_712",
                "PRIVATE_CATEGORY_712"
            ),
            (
                "answer key",
                "answer: PRIVATE_ANSWER_713",
                "PRIVATE_ANSWER_713"
            ),
            (
                "chat message key",
                "chat_message=\"PRIVATE_CHAT_714\"",
                "PRIVATE_CHAT_714"
            ),
            (
                "failureMessage key",
                "failed: failureMessage=PRIVATE_FAILURE_715",
                "PRIVATE_FAILURE_715"
            ),
            (
                "full-width Chinese key delimiter",
                "message：PRIVATE_MSG_716",
                "PRIVATE_MSG_716"
            ),
        ]

        for (name, input, sentinel) in cases {
            let output = redactor.sanitizeLogMessage(input)
            checkRedacted(
                &result,
                name: "user content omitted from \(name)",
                text: output,
                forbidden: [sentinel],
                expected: ["[用户交易或原文内容已省略]"]
            )
        }

        let safeLogs = [
            "Store 初始化完成：交易 8 笔 · 分类 12 · 账户 4 · 账本 2 · 文件 moneynote.json",
            "账本写入磁盘失败，交易已从内存回滚。",
            "ModelDownload 下载完成并校验通过 VisionPsy2-850M",
            "EntryJournal 归档 4 条已结束记录，活动日志保留 2 条",
        ]
        for safeLog in safeLogs {
            pass(
                &result,
                redactor.sanitizeLogMessage(safeLog) == safeLog,
                "safe diagnostic log remains available: \(safeLog)"
            )
        }
    }

    // MARK: - 完整上下文

    private static func checkReportContext(_ result: inout Result) {
        var snapshot = DiagnosticReportSnapshot()
        snapshot.generatedAt = Date(timeIntervalSince1970: 1_800_000_000)
        snapshot.appVersion = "2.3.4"
        snapshot.appBuild = "567"
        snapshot.operatingSystem = "iOS 26.0 /Users/alice/PrivateOS"
        snapshot.deviceType = "iPhone"
        snapshot.ai = DiagnosticAISnapshot(
            mode: "本地",
            localEngine: "离线模型",
            selectedModelID: "selected-model-9",
            modelCapability: "vision（视觉理解）",
            thinkingSummary: "toggleable（默认开启）",
            samplingSummary: "temperature=0.7, topK=100",
            contextSummary: "contextLength=4096, batchSize=4096",
            cloudModelID: "glm-private-test",
            cloudKeyConfigured: true,
            cloudEndpointConfigured: true,
            cloudSamplingSummary: "temperature=0.1（固定）"
        )
        snapshot.models = [
            DiagnosticModelSnapshot(
                id: "vision-test",
                displayName: "Vision Test",
                capability: "vision（视觉理解）",
                thinkingSummary: "forcedOff",
                samplingSummary: "temperature=0.7, topK=100",
                isReady: true,
                diskBytes: 1_200_000_000,
                expectedBytes: 1_500_000_000,
                files: [
                    DiagnosticModelFileSnapshot(
                        name: "vision.gguf",
                        isPresent: true,
                        actualBytes: 1_200_000_000,
                        expectedBytes: 1_200_000_000
                    ),
                    DiagnosticModelFileSnapshot(
                        name: "mmproj.gguf",
                        isPresent: false,
                        actualBytes: 0,
                        expectedBytes: 300_000_000
                    ),
                ]
            ),
            DiagnosticModelSnapshot(
                id: "small-test",
                displayName: "Small Test",
                capability: "text（文字）",
                thinkingSummary: "toggleable（默认关闭）",
                samplingSummary: "temperature=0.1",
                isReady: false,
                diskBytes: 50_000_000,
                expectedBytes: 200_000_000,
                files: [
                    DiagnosticModelFileSnapshot(
                        name: "small.gguf",
                        isPresent: true,
                        actualBytes: 50_000_000,
                        expectedBytes: 200_000_000
                    ),
                ]
            ),
        ]
        snapshot.ledger = DiagnosticLedgerSnapshot(
            transactionCount: 42,
            categoryCount: 13,
            accountCount: 5,
            bookCount: 3,
            budgetCount: 7,
            recurringRuleCount: 4,
            savingsGoalCount: 2,
            memoryRevision: 88,
            hasUnsavedChanges: true,
            diskState: "可读",
            diskGeneration: 19,
            diskRevision: 81,
            persistenceIssue: "PRESERVED_SAFE_ISSUE token=issue-secret-717 /Users/alice/secret.json"
        )

        let baseTime = Date(timeIntervalSinceReferenceDate: 810_000_000)
        snapshot.journal = DiagnosticJournalSnapshot(
            activeCount: 6,
            archiveCount: 11,
            statusCounts: [
                "pending": 1,
                "committed": 2,
                "failed": 2,
                "undoing": 0,
                "undone": 1,
                "custom-status": 1,
            ],
            recentFailures: [
                DiagnosticJournalFailureSnapshot(
                    occurredAt: baseTime,
                    summary: "FAILURE_OLDER_SAFE"
                ),
                DiagnosticJournalFailureSnapshot(
                    occurredAt: baseTime.addingTimeInterval(20),
                    summary: "FAILURE_MIDDLE_SAFE token=middle-token"
                ),
                DiagnosticJournalFailureSnapshot(
                    occurredAt: baseTime.addingTimeInterval(40),
                    summary: "FAILURE_NEWEST_SAFE /Users/alice/private.log"
                ),
            ],
            state: "活动日志可读；分片归档 11 条"
        )
        snapshot.logEntries = [
            DiagnosticLogEntrySnapshot(
                time: baseTime.addingTimeInterval(30),
                level: "错误",
                category: "AI 识别",
                tag: "Newest",
                message: "NEWEST_RETAINED_SAFE host=PrivateHostName_3344"
            ),
            DiagnosticLogEntrySnapshot(
                time: baseTime.addingTimeInterval(20),
                level: "警告",
                category: "AI 识别",
                tag: "Private",
                message: "OCR 全文: PRIVATE_LOG_SENTINEL_718 星巴克 38.80"
            ),
            DiagnosticLogEntrySnapshot(
                time: baseTime.addingTimeInterval(10),
                level: "信息",
                category: "模型下载",
                tag: "Older",
                message: "OLDER_RETAINED_SAFE"
            ),
            DiagnosticLogEntrySnapshot(
                time: baseTime,
                level: "调试",
                category: "启动",
                tag: "Dropped",
                message: "OLDEST_DROPPED_SAFE_719"
            ),
        ]
        snapshot.sensitiveValues = [
            "PrivateHostName_3344",
            "SECRET_CLOUD_KEY_999",
            "https://private-gateway.invalid/secret",
        ]

        var limits = DiagnosticReportLimits()
        limits.maximumFailureEntries = 2
        limits.maximumLogEntries = 3
        let report = DiagnosticReportBuilder.build(snapshot, limits: limits)

        let expectedContext = [
            "MoneyNote 脱敏诊断报告",
            "隐私提示: 本报告已脱敏但仍请检查后再分享。",
            "应用版本: 2.3.4",
            "Build: 567",
            "系统: iOS 26.0 [本地路径已脱敏]",
            "设备类型: iPhone",
            "AI 模式: 本地",
            "本地引擎: 离线模型",
            "本地模型 ID: selected-model-9",
            "模型能力: vision（视觉理解）",
            "Thinking: toggleable（默认开启）",
            "采样摘要: temperature=0.7, topK=100",
            "上下文摘要: contextLength=4096, batchSize=4096",
            "云端模型 ID: glm-private-test",
            "云端 API Key: 已配置（值已隐藏）",
            "云端 Endpoint: 已配置（URL 已隐藏）",
            "云端采样摘要: temperature=0.1（固定）",
            "vision-test (Vision Test)",
            "就绪=是",
            "文件=1/2",
            "mmproj.gguf | 缺失",
            "small-test (Small Test)",
            "就绪=否",
            "模型占用合计:",
            "1.20 GB (1200000000 B)",
            "1.50 GB (1500000000 B)",
            "记录计数: 交易=42 分类=13 账户=5 账本=3 预算=7 周期规则=4 储蓄目标=2",
            "内存 revision: 88",
            "未保存修改: 是",
            "磁盘存档状态: 可读",
            "磁盘 generation: 19",
            "磁盘 revision: 81",
            "持久化问题: PRESERVED_SAFE_ISSUE token=[已脱敏] [本地路径已脱敏]",
            "活动记录: 6",
            "归档记录: 11",
            "活动状态分布: pending=1, committed=2, failed=2, undoing=0, undone=1, custom-status=1",
            "日志状态: 活动日志可读；分片归档 11 条",
            "最近失败摘要（另有 1 条较旧失败未展开）:",
            "FAILURE_NEWEST_SAFE [本地路径已脱敏]",
            "FAILURE_MIDDLE_SAFE token=[已脱敏]",
            "隐私说明: 失败摘要仅含状态与脱敏说明，不包含商户、金额、备注或交易原文。",
            "[日志尾部]",
            "日志总数: 4 条；本条最多保留最近 3 条，每行最多 800 字符。",
            "NEWEST_RETAINED_SAFE host=[已脱敏]",
            "OLDER_RETAINED_SAFE",
            "[用户交易或原文内容已省略]",
            "[截断说明] 原日志 4 条，因条数或报告长度限制省略 1 条，实际保留 3 条。",
        ]
        var allContextPresent = true
        for expected in expectedContext where !report.contains(expected) {
            allContextPresent = false
            fail(&result, "report context is missing: \(expected)")
        }
        if allContextPresent {
            pass(&result, true, "report contains app, AI, model, ledger, journal and log context")
        }

        let forbidden = [
            "PRIVATE_LOG_SENTINEL_718",
            "PRIVATE_ALICE",
            "/Users/alice/private.log",
            "issue-secret-717",
            "middle-token",
            "FAILURE_OLDER_SAFE",
            "OLDEST_DROPPED_SAFE_719",
            "PrivateHostName_3344",
            "SECRET_CLOUD_KEY_999",
            "private-gateway.invalid",
        ]
        checkRedacted(
            &result,
            name: "full report omits user content and sensitive values",
            text: report,
            forbidden: forbidden
        )
        if let newestIndex = report.range(of: "NEWEST_RETAINED_SAFE")?.lowerBound,
           let olderIndex = report.range(of: "OLDER_RETAINED_SAFE")?.lowerBound,
           let newestFailureIndex = report.range(of: "FAILURE_NEWEST_SAFE")?.lowerBound,
           let middleFailureIndex = report.range(of: "FAILURE_MIDDLE_SAFE")?.lowerBound {
            pass(
                &result,
                olderIndex < newestIndex,
                "log tail is rendered oldest-to-newest"
            )
            pass(
                &result,
                newestFailureIndex < middleFailureIndex,
                "recent failures are ordered newest-first"
            )
        } else {
            fail(&result, "report contains ordered markers for logs and failures")
        }

        snapshot.journal.recentFailures = [
            DiagnosticJournalFailureSnapshot(
                occurredAt: baseTime,
                summary: "商户=PRIVATE_FAILURE_MERCHANT_720 金额=88"
            ),
        ]
        let redactedFailureReport = DiagnosticReportBuilder.build(snapshot, limits: limits)
        checkRedacted(
            &result,
            name: "free-text failure summaries containing transaction data are omitted",
            text: redactedFailureReport,
            forbidden: ["PRIVATE_FAILURE_MERCHANT_720", "商户=PRIVATE_FAILURE", "金额=88"],
            expected: ["[用户交易或原文内容已省略]"]
        )
    }

    // MARK: - 排序与边界

    private static func checkReportOrderingAndBounds(_ result: inout Result) {
        let baseTime = Date(timeIntervalSinceReferenceDate: 820_000_000)
        var snapshot = DiagnosticReportSnapshot()
        snapshot.models = []
        snapshot.logEntries = (0..<8).map { index in
            DiagnosticLogEntrySnapshot(
                time: baseTime.addingTimeInterval(Double(index)),
                level: "信息",
                category: "数据",
                tag: "TAIL_\(index)",
                message: "SAFE_MESSAGE_\(index) "
                    + String(repeating: "trace-step ", count: 30)
            )
        }.reversed()

        var limits = DiagnosticReportLimits()
        limits.maximumLogEntries = 4
        limits.maximumLogLineCharacters = 120
        limits.maximumLogCharacters = 1_200
        limits.maximumFailureEntries = 0
        snapshot.journal.recentFailures = [
            DiagnosticJournalFailureSnapshot(
                occurredAt: baseTime,
                summary: "未展开失败"
            ),
        ]
        let report = DiagnosticReportBuilder.build(snapshot, limits: limits)

        pass(
            &result,
            report.contains("日志总数: 8 条；本条最多保留最近 4 条，每行最多 120 字符。"),
            "log header describes configured entry and line limits"
        )
        pass(
            &result,
            report.contains("实际保留 4 条"),
            "log tail retains only the newest configured number of entries"
        )
        pass(
            &result,
            !report.contains("SAFE_MESSAGE_0 ") && report.contains("SAFE_MESSAGE_7 "),
            "log tail drops oldest entries and keeps newest entries"
        )
        pass(
            &result,
            report.contains("最近失败摘要（另有 1 条失败未展开）:")
                && !report.contains("- failed |"),
            "zero failure display limit still explains omitted failures"
        )
        if let tailRange = report.range(of: "[日志尾部]") {
            let tail = String(report[tailRange.lowerBound...])
            pass(
                &result,
                tail.count <= limits.maximumLogCharacters,
                "log section respects its character budget"
            )
        } else {
            fail(&result, "report contains a log-tail section")
        }
        let entryLines = report.components(separatedBy: "\n").filter {
            $0.contains("][信息][数据] TAIL_")
        }
        pass(
            &result,
            !entryLines.isEmpty && entryLines.allSatisfy { $0.count <= 120 },
            "every rendered log line respects the per-line character limit"
        )
        pass(
            &result,
            entryLines.allSatisfy { $0.contains("…[已截断]") },
            "overlong log lines are visibly marked as truncated"
        )

        var tightLimits = DiagnosticReportLimits()
        tightLimits.maximumReportCharacters = 700
        tightLimits.maximumLogEntries = 100
        let tightReport = DiagnosticReportBuilder.build(snapshot, limits: tightLimits)
        pass(
            &result,
            tightReport.count <= 700,
            "whole report respects maximumReportCharacters"
        )
        pass(
            &result,
            tightReport.contains("[截断说明]") || tightReport.contains("截断"),
            "whole-report truncation is explained"
        )

        var zeroLimits = DiagnosticReportLimits()
        zeroLimits.maximumReportCharacters = 0
        zeroLimits.maximumLogCharacters = 0
        zeroLimits.maximumLogEntries = 0
        zeroLimits.maximumLogLineCharacters = 0
        zeroLimits.maximumFailureCharacters = 0
        let minimumReport = DiagnosticReportBuilder.build(snapshot, limits: zeroLimits)
        pass(
            &result,
            minimumReport.count == 1,
            "non-positive report limits degrade safely to a one-character report"
        )

        var lineLimit = DiagnosticReportLimits()
        lineLimit.maximumLogEntries = 1
        lineLimit.maximumLogLineCharacters = 40
        let lineReport = DiagnosticReportBuilder.build(snapshot, limits: lineLimit)
        let clippedLines = lineReport.components(separatedBy: "\n").filter {
            $0.contains("][信息][数据]")
        }
        pass(
            &result,
            clippedLines.count == 1
                && clippedLines[0].count == 40
                && clippedLines[0].hasSuffix("…[已截断]"),
            "configured per-line limit below the default minimum is still honored"
        )

        let clean = DiagnosticRedactor().cleanUserFreeText(
            String(repeating: "a", count: 100),
            limit: 24
        )
        pass(
            &result,
            clean.count == 24 && clean.hasSuffix("…[已截断]"),
            "free-text clipping honors arbitrary positive limits"
        )
    }

    // MARK: - 提交日志、归档与只读行为

    private static func checkJournalMetadata(_ result: inout Result) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("moneynote-diagnostic-report-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        checkMissingJournalMetadata(in: directory, result: &result)
        checkActiveAndArchivedMetadata(in: directory, result: &result)
        checkLegacyMapAndFallbackStatuses(in: directory, result: &result)
        checkMalformedAndUnreadableMetadata(in: directory, result: &result)
        checkShardOnlyAndBackupHandling(in: directory, result: &result)
    }

    private static func checkMissingJournalMetadata(
        in directory: URL,
        result: inout Result
    ) {
        let missingDirectory = directory.appendingPathComponent("missing")
        let snapshot = DiagnosticJournalMetadataReader.read(
            activeJournalURL: missingDirectory.appendingPathComponent("entry-journal.json"),
            legacyArchiveURL: missingDirectory.appendingPathComponent("entry-journal.archive.json"),
            archiveStoreURL: missingDirectory.appendingPathComponent("entry-journal.archive.store")
        )
        pass(
            &result,
            snapshot.activeCount == 0 && snapshot.archiveCount == 0,
            "missing active journal and archives report zero readable records"
        )
        pass(
            &result,
            snapshot.state.contains("活动日志未创建") && snapshot.state.contains("提交归档未创建"),
            "missing journal metadata is explained without creating files"
        )
    }

    private static func checkActiveAndArchivedMetadata(
        in directory: URL,
        result: inout Result
    ) {
        let fixtureDirectory = directory.appendingPathComponent("active-fixture")
        let activeURL = fixtureDirectory.appendingPathComponent("entry-journal.json")
        let legacyURL = fixtureDirectory.appendingPathComponent("entry-journal.archive.json")
        let storeURL = fixtureDirectory.appendingPathComponent("entry-journal.archive.store")
        let commitsURL = storeURL.appendingPathComponent("commits")
        let baseDate = Date(timeIntervalSinceReferenceDate: 830_000_000)
        let records: [[String: Any]] = [
            ["commitID": "c1", "status": "pending"],
            ["commitID": "c2", "status": "committed"],
            [
                "commitID": "c3",
                "status": "failed",
                "updatedAt": baseDate.addingTimeInterval(100).timeIntervalSinceReferenceDate,
                "failureMessage": "FAILURE_NEWEST /Users/alice/acct.json",
                "entry": [
                    "merchant": "PRIVATE_JOURNAL_MERCHANT_721",
                    "amountCents": 9988,
                    "note": "PRIVATE_JOURNAL_NOTE_722",
                ],
            ],
            [
                "commitID": "c4",
                "status": "failed",
                "updatedAt": baseDate.addingTimeInterval(50).timeIntervalSinceReferenceDate,
                "failureMessage": "FAILURE_SECOND token=journal-token-723",
            ],
            [
                "commitID": "c5",
                "committedAt": baseDate.addingTimeInterval(10).timeIntervalSinceReferenceDate,
            ],
            [
                "commitID": "c6",
                "undoneAt": baseDate.addingTimeInterval(15).timeIntervalSinceReferenceDate,
            ],
            ["commitID": "c7", "status": "undoing"],
            ["commitID": "c8", "status": "failed"],
        ]
        do {
            try FileManager.default.createDirectory(at: fixtureDirectory, withIntermediateDirectories: true)
            let activeData = try JSONSerialization.data(withJSONObject: [
                "schemaVersion": 1,
                "records": records,
            ])
            try activeData.write(to: activeURL)
            let legacyData = try JSONSerialization.data(
                withJSONObject: Array(records.prefix(2))
            )
            try legacyData.write(to: legacyURL)
            try writeShard("{\"commitID\":\"archive-1\"}", to: commitsURL.appendingPathComponent("aa/a1.json"))
            try writeShard("{\"commitID\":\"archive-2\"}", to: commitsURL.appendingPathComponent("bb/b2.json"))
            try writeShard("{\"ignored\":true}", to: commitsURL.appendingPathComponent("legacy-source-backup.json"))
            try writeShard("{\"ignored\":true}", to: storeURL.appendingPathComponent("keys/kk/key.json"))
            try writeShard("ignored", to: commitsURL.appendingPathComponent("notes.txt"))

            let beforeActive = try Data(contentsOf: activeURL)
            let snapshot = DiagnosticJournalMetadataReader.read(
                activeJournalURL: activeURL,
                legacyArchiveURL: legacyURL,
                archiveStoreURL: storeURL,
                maximumFailures: 2
            )
            let afterActive = try Data(contentsOf: activeURL)

            pass(&result, snapshot.activeCount == 8, "active journal counts all readable records")
            pass(&result, snapshot.archiveCount == 4, "legacy archive and nested commit shards are counted together")
            pass(
                &result,
                snapshot.state.contains("活动日志可读")
                    && snapshot.state.contains("旧版聚合归档 2 条")
                    && snapshot.state.contains("分片归档 2 条"),
                "journal state describes active and archive readability"
            )
            pass(
                &result,
                snapshot.statusCounts == [
                    "pending": 1,
                    "committed": 2,
                    "failed": 3,
                    "undoing": 1,
                    "undone": 1,
                ],
                "active status distribution includes explicit and legacy-derived states"
            )
            pass(
                &result,
                snapshot.recentFailures.count == 2
                    && snapshot.recentFailures[0].summary == "FAILURE_NEWEST /Users/alice/acct.json"
                    && snapshot.recentFailures[1].summary == "FAILURE_SECOND token=journal-token-723",
                "failure metadata keeps only the newest configured failures"
            )
            if let newestDate = snapshot.recentFailures.first?.occurredAt {
                pass(
                    &result,
                    abs(newestDate.timeIntervalSince(baseDate.addingTimeInterval(100))) < 0.001,
                    "journal reference-date timestamps decode accurately"
                )
            } else {
                fail(&result, "newest failure timestamp is decoded")
            }
            pass(
                &result,
                beforeActive == afterActive,
                "metadata reading does not rewrite the active journal"
            )

            let report = DiagnosticReportBuilder.build(DiagnosticReportSnapshot(
                journal: snapshot,
                logEntries: []
            ))
            checkRedacted(
                &result,
                name: "journal-derived report exposes only redacted failure metadata",
                text: report,
                forbidden: [
                    "PRIVATE_JOURNAL_MERCHANT_721",
                    "PRIVATE_JOURNAL_NOTE_722",
                    "journal-token-723",
                    "/Users/alice/acct.json",
                ],
                expected: [
                    "活动记录: 8",
                    "归档记录: 4",
                    "FAILURE_NEWEST [本地路径已脱敏]",
                    "FAILURE_SECOND token=[已脱敏]",
                ]
            )
        } catch {
            fail(&result, "active/archive metadata fixture threw: \(error)")
        }
    }

    private static func checkLegacyMapAndFallbackStatuses(
        in directory: URL,
        result: inout Result
    ) {
        let fixtureDirectory = directory.appendingPathComponent("legacy-map")
        let activeURL = fixtureDirectory.appendingPathComponent("entry-journal.json")
        let legacyURL = fixtureDirectory.appendingPathComponent("entry-journal.archive.json")
        let storeURL = fixtureDirectory.appendingPathComponent("entry-journal.archive.store")
        do {
            try FileManager.default.createDirectory(at: fixtureDirectory, withIntermediateDirectories: true)
            let legacyMap: [String: Any] = [
                "commit-a": [
                    "status": "committed",
                    "entry": ["note": "PRIVATE_MAP_NOTE_724"],
                ],
                "commit-b": [
                    "status": "failed",
                    "failureMessage": "FAILURE_MAP token=map-token-725",
                ],
                "commit-c": [
                    "committedAt": 830_000_010,
                ],
            ]
            let data = try JSONSerialization.data(withJSONObject: legacyMap)
            try data.write(to: activeURL)

            let snapshot = DiagnosticJournalMetadataReader.read(
                activeJournalURL: activeURL,
                legacyArchiveURL: legacyURL,
                archiveStoreURL: storeURL
            )
            pass(&result, snapshot.activeCount == 3, "legacy map active journal remains readable")
            pass(
                &result,
                snapshot.statusCounts["committed"] == 2
                    && snapshot.statusCounts["failed"] == 1,
                "legacy map status fallbacks are counted"
            )
            pass(
                &result,
                snapshot.recentFailures.count == 1
                    && snapshot.recentFailures[0].occurredAt == nil,
                "failed record without timestamp remains inspectable"
            )
            pass(
                &result,
                snapshot.archiveCount == 0 && snapshot.state.contains("提交归档未创建"),
                "absent archive store reports zero without creating files"
            )
        } catch {
            fail(&result, "legacy map metadata fixture threw: \(error)")
        }
    }

    private static func checkMalformedAndUnreadableMetadata(
        in directory: URL,
        result: inout Result
    ) {
        let malformedDirectory = directory.appendingPathComponent("malformed")
        let malformedActive = malformedDirectory.appendingPathComponent("entry-journal.json")
        let malformedArchive = malformedDirectory.appendingPathComponent("entry-journal.archive.json")
        let archiveStore = malformedDirectory.appendingPathComponent("entry-journal.archive.store")
        do {
            try FileManager.default.createDirectory(at: malformedDirectory, withIntermediateDirectories: true)
            try Data("{\"records\":[".utf8).write(to: malformedActive)
            try Data("not-json".utf8).write(to: malformedArchive)
            let snapshot = DiagnosticJournalMetadataReader.read(
                activeJournalURL: malformedActive,
                legacyArchiveURL: malformedArchive,
                archiveStoreURL: archiveStore
            )
            pass(&result, snapshot.activeCount == nil, "malformed active journal has unknown count")
            pass(
                &result,
                snapshot.state.contains("活动日志格式异常")
                    && snapshot.state.contains("旧版聚合归档格式异常"),
                "malformed journal and archive are diagnosed without exposing decoder details"
            )
            pass(
                &result,
                snapshot.statusCounts.isEmpty && snapshot.recentFailures.isEmpty,
                "malformed journal yields no fabricated status metadata"
            )
        } catch {
            fail(&result, "malformed metadata fixture threw: \(error)")
        }

        let unreadableDirectory = directory.appendingPathComponent("unreadable")
        let unreadableFile = unreadableDirectory.appendingPathComponent("entry-journal.json")
        do {
            try FileManager.default.createDirectory(at: unreadableDirectory, withIntermediateDirectories: true)
            try Data("[]".utf8).write(to: unreadableFile)
            try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: unreadableFile.path)
            defer {
                _ = try? FileManager.default.setAttributes(
                    [.posixPermissions: 0o600],
                    ofItemAtPath: unreadableFile.path
                )
            }
            let snapshot = DiagnosticJournalMetadataReader.read(
                activeJournalURL: unreadableFile,
                legacyArchiveURL: unreadableDirectory.appendingPathComponent("entry-journal.archive.json"),
                archiveStoreURL: unreadableDirectory.appendingPathComponent("entry-journal.archive.store")
            )
            pass(&result, snapshot.activeCount == nil, "unreadable active journal has unknown count")
            pass(
                &result,
                snapshot.state.contains("活动日志不可读取"),
                "unreadable active journal is diagnosed without failing export"
            )
        } catch {
            fail(&result, "unreadable metadata fixture threw: \(error)")
        }
    }

    private static func checkShardOnlyAndBackupHandling(
        in directory: URL,
        result: inout Result
    ) {
        let fixtureDirectory = directory.appendingPathComponent("shard-only")
        let activeURL = fixtureDirectory.appendingPathComponent("entry-journal.json")
        let legacyURL = fixtureDirectory.appendingPathComponent("entry-journal.archive.json")
        let storeURL = fixtureDirectory.appendingPathComponent("entry-journal.archive.store")
        let commitsURL = storeURL.appendingPathComponent("commits")
        do {
            try writeShard("{}", to: commitsURL.appendingPathComponent("01/one.json"))
            try writeShard("{}", to: commitsURL.appendingPathComponent("02/two.json"))
            try writeShard("{}", to: commitsURL.appendingPathComponent("03/three.json"))
            try writeShard("{}", to: commitsURL.appendingPathComponent("legacy-source-old.json"))
            let snapshot = DiagnosticJournalMetadataReader.read(
                activeJournalURL: activeURL,
                legacyArchiveURL: legacyURL,
                archiveStoreURL: storeURL
            )
            pass(
                &result,
                snapshot.archiveCount == 3,
                "shard-only archive counts commit shards and ignores migration backup files"
            )
            pass(
                &result,
                snapshot.state.contains("分片归档 3 条")
                    && !snapshot.state.contains("旧版聚合归档 0 条"),
                "shard-only archive state reports only the present archive kind"
            )
        } catch {
            fail(&result, "shard-only metadata fixture threw: \(error)")
        }
    }

    // MARK: - Helpers

    private static func writeShard(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data(text.utf8).write(to: url)
    }

    private static func checkRedacted(
        _ result: inout Result,
        name: String,
        text: String,
        forbidden: [String],
        expected: [String] = []
    ) {
        let lower = text.lowercased()
        for value in forbidden where lower.contains(value.lowercased()) {
            fail(&result, "\(name): leaked '\(value)'")
            return
        }
        for value in expected where !text.contains(value) {
            fail(&result, "\(name): missing expected '\(value)' in '\(text.prefix(240))'")
            return
        }
        pass(&result, true, name)
    }

    private static func pass(
        _ result: inout Result,
        _ condition: Bool,
        _ name: String
    ) {
        if condition {
            result.passed += 1
        } else {
            fail(&result, name)
        }
    }

    private static func fail(_ result: inout Result, _ name: String) {
        result.failed += 1
        result.details.append("FAIL: \(name)")
    }
}
