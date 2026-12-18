#if DEBUG
import Foundation

enum EntryPipelineSelfTest {
    struct Result: CustomStringConvertible {
        var passed: Int
        var failed: Int
        var details: [String]

        var succeeded: Bool {
            failed == 0
        }

        var description: String {
            "Entry pipeline self-test: \(passed) passed, \(failed) failed"
                + (details.isEmpty ? "" : "\n" + details.joined(separator: "\n"))
        }
    }

    static func run() -> Result {
        var result = Result(passed: 0, failed: 0, details: [])
        checkPipelineBasics(&result)
        checkPriorityOrder(&result)
        checkAmbiguity(&result)
        checkTransferRules(&result)
        checkDuplicateAndConflict(&result)
        checkHardErrors(&result)
        checkModelBoundary(&result)
        return result
    }

    private static let timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .gmt
    private static let now = date("2026-12-16 14:00")

    private static func checkPipelineBasics(_ result: inout Result) {
        let catalog = catalogWithDefaults()
        let extraction = CaptureExtraction(
            source: .text,
            amountYuanText: "-12.50",
            type: .expense,
            dateText: "2026-12-16 12:30"
        )
        let plan = EntryPipeline().plan(
            extraction: extraction,
            catalog: catalog,
            now: now
        )
        guard case .autoPost(_, let entry, let warnings) = plan else {
            fail(&result, "valid expense should auto-post")
            return
        }
        pass(&result, entry.amountCents == 1250, "amount converts to integer cents")
        pass(&result, entry.categoryId == "exp_food", "default category resolves")
        pass(&result, entry.accountId == "acc_wechat", "default account resolves")
        pass(&result, entry.date.legacyTransactionString() == "2026-12-16 12:30", "date semantics preserved")
        pass(&result, warnings.contains(where: { $0.code == .missingMerchant }), "missing merchant is soft")
        pass(&result, warnings.contains(where: { $0.code == .missingNote }), "missing note is soft")

        let missingDate = CaptureExtraction(
            source: .vision,
            amountYuanText: "8.80",
            type: .expense,
            merchant: "早餐店"
        )
        let missingDatePlan = EntryPipeline().plan(
            extraction: missingDate,
            catalog: catalog,
            now: now
        )
        if case .autoPost(let draft, _, let softWarnings) = missingDatePlan {
            pass(&result, draft.date != nil, "missing date gets a default value")
            pass(&result, softWarnings.contains(where: { $0.code == .dateDefaulted }), "default date is soft")
        } else {
            fail(&result, "missing date should remain auto-postable")
        }
    }

    private static func checkPriorityOrder(_ result: inout Result) {
        let history = [
            Transaction(
                id: "history-1",
                amountCents: 1800,
                type: .expense,
                categoryId: "exp_fun",
                bookId: "book_daily",
                accountId: "acc_alipay",
                merchant: "咖啡店",
                date: "2026-12-10 09:00"
            ),
            Transaction(
                id: "history-2",
                amountCents: 2200,
                type: .expense,
                categoryId: "exp_fun",
                bookId: "book_daily",
                accountId: "acc_alipay",
                merchant: "咖啡店",
                date: "2026-12-11 09:00"
            ),
        ]
        let extraction = CaptureExtraction(
            source: .text,
            amountYuanText: "32",
            type: .expense,
            dateText: "2026-12-16 10:00",
            merchant: "咖啡店",
            categoryHint: "餐饮",
            accountHint: "支付宝"
        )

        var defaultsCatalog = catalogWithDefaults()
        defaultsCatalog.transactions = history
        let defaultPlan = EntryPipeline().plan(
            extraction: extraction,
            catalog: defaultsCatalog,
            now: now
        )
        if case .autoPost(let draft, _, _) = defaultPlan {
            pass(&result, draft.categoryId == "exp_food", "extraction category beats default")
            pass(&result, draft.provenance(for: .category).source == .extraction, "extraction source recorded")
            pass(&result, draft.accountId == "acc_alipay", "extraction account beats default")
        } else {
            fail(&result, "extraction should beat defaults")
        }

        let historyCatalog = LedgerCatalog(
            transactions: history,
            currentBookId: "book_daily"
        )
        let historyExtraction = CaptureExtraction(
            source: .text,
            amountYuanText: "32",
            type: .expense,
            dateText: "2026-12-16 10:00",
            merchant: "咖啡店"
        )
        let historyPlan = EntryPipeline().plan(
            extraction: historyExtraction,
            catalog: historyCatalog,
            now: now
        )
        if case .autoPost(let draft, _, _) = historyPlan {
            pass(&result, draft.categoryId == "exp_fun", "high-consistency history fills category")
            pass(&result, draft.accountId == "acc_alipay", "high-consistency history fills account")
            pass(&result, draft.provenance(for: .category).source == .history, "history source recorded")
        } else {
            fail(&result, "high-consistency history should resolve")
        }

        let userInput = ExplicitEntryInput(
            categoryId: "exp_transport",
            accountId: "acc_cash",
            merchant: "用户指定"
        )
        let userPlan = EntryPipeline().plan(
            extraction: extraction,
            catalog: historyCatalog,
            explicitInput: userInput,
            now: now
        )
        if case .autoPost(let draft, _, _) = userPlan {
            pass(&result, draft.categoryId == "exp_transport", "explicit user category wins")
            pass(&result, draft.accountId == "acc_cash", "explicit user account wins")
            pass(&result, draft.merchant == "用户指定", "explicit user text wins")
        } else {
            fail(&result, "explicit user input should win")
        }
    }

    private static func checkAmbiguity(_ result: inout Result) {
        let customCategories = Category.defaults + [
            Category(id: "exp_coffee_a", name: "咖啡饮品", type: .expense, icon: "", builtin: false),
            Category(id: "exp_coffee_b", name: "咖啡烘焙", type: .expense, icon: "", builtin: false),
        ]
        let customAccounts = Account.defaults + [
            Account(id: "acc_cmb_a", name: "招商银行工资卡", icon: "", currency: "CNY"),
            Account(id: "acc_cmb_b", name: "招商银行信用卡", icon: "", currency: "CNY"),
        ]
        let catalog = LedgerCatalog(
            categories: customCategories,
            accounts: customAccounts,
            currentBookId: "book_daily"
        )
        let extraction = CaptureExtraction(
            source: .vision,
            amountYuanText: "28.00",
            type: .expense,
            dateText: "2026-12-16 09:00",
            merchant: "咖啡",
            categoryHint: "咖啡",
            accountHint: "招商"
        )
        let plan = EntryPipeline().plan(
            extraction: extraction,
            catalog: catalog,
            now: now
        )
        guard case .needsCorrection(let draft, let validation) = plan else {
            fail(&result, "ambiguous entities must not auto-post")
            return
        }
        pass(&result, draft.categoryId == nil, "ambiguous category has no fabricated ID")
        pass(&result, draft.accountId == nil, "ambiguous account has no fabricated ID")
        pass(&result, draft.provenance(for: .category).status == .ambiguous, "category ambiguity retained")
        pass(&result, draft.provenance(for: .account).status == .ambiguous, "account ambiguity retained")
        pass(&result, validation.errorCodes.contains(.categoryAmbiguous), "category ambiguity is hard")
        pass(&result, validation.errorCodes.contains(.accountAmbiguous), "account ambiguity is hard")
        pass(&result, draft.provenance(for: .category).candidates.count == 2, "category candidates retained")
        pass(&result, draft.provenance(for: .account).candidates.count == 2, "account candidates retained")
    }

    private static func checkTransferRules(_ result: inout Result) {
        let catalog = LedgerCatalog(currentBookId: "book_daily")
        let valid = CaptureExtraction(
            source: .text,
            amountYuanText: "500",
            type: .transfer,
            dateText: "2026-12-16 11:00",
            fromAccountHint: "现金",
            toAccountHint: "银行卡"
        )
        let validPlan = EntryPipeline().plan(extraction: valid, catalog: catalog, now: now)
        if case .autoPost(_, let entry, _) = validPlan {
            pass(&result, entry.categoryId == "trf_default", "unique transfer category resolves")
            pass(&result, entry.accountId == "acc_cash" && entry.toAccountId == "acc_card", "transfer accounts resolve")
        } else {
            fail(&result, "valid transfer should auto-post")
        }

        let sameAccount = CaptureExtraction(
            source: .text,
            amountYuanText: "500",
            type: .transfer,
            dateText: "2026-12-16 11:00",
            fromAccountHint: "现金",
            toAccountHint: "现金"
        )
        if case .needsCorrection(_, let validation) = EntryPipeline().plan(
            extraction: sameAccount,
            catalog: catalog,
            now: now
        ) {
            pass(&result, validation.errorCodes.contains(.sameTransferAccount), "same transfer accounts rejected")
        } else {
            fail(&result, "same transfer accounts must require correction")
        }

        let missingDestination = CaptureExtraction(
            source: .text,
            amountYuanText: "500",
            type: .transfer,
            dateText: "2026-12-16 11:00",
            fromAccountHint: "现金"
        )
        if case .needsCorrection(_, let validation) = EntryPipeline().plan(
            extraction: missingDestination,
            catalog: catalog,
            now: now
        ) {
            pass(&result, validation.errorCodes.contains(.toAccountMissing), "transfer requires destination")
        } else {
            fail(&result, "transfer missing destination must require correction")
        }

        let nontransferDestination = CaptureExtraction(
            source: .text,
            amountYuanText: "20",
            type: .expense,
            dateText: "2026-12-16 11:00",
            categoryHint: "餐饮",
            accountHint: "现金",
            toAccountHint: "银行卡"
        )
        if case .needsCorrection(_, let validation) = EntryPipeline().plan(
            extraction: nontransferDestination,
            catalog: catalog,
            now: now
        ) {
            pass(
                &result,
                validation.errorCodes.contains(.unexpectedDestinationAccount),
                "non-transfer destination rejected"
            )
        } else {
            fail(&result, "non-transfer destination must require correction")
        }
    }

    private static func checkDuplicateAndConflict(_ result: inout Result) {
        let existing = Transaction(
            id: "existing-1",
            amountCents: 2500,
            type: .expense,
            categoryId: "exp_food",
            bookId: "book_daily",
            accountId: "acc_wechat",
            merchant: "面馆",
            date: "2026-12-16 12:30"
        )
        var catalog = LedgerCatalog(currentBookId: "book_daily")
        catalog.transactions = [existing]

        let duplicate = CaptureExtraction(
            source: .text,
            amountYuanText: "25.00",
            type: .expense,
            dateText: "2026-12-16 12:30",
            merchant: "面馆",
            categoryHint: "餐饮",
            accountHint: "微信"
        )
        if case .requiresReview(_, _, let reasons, _) = EntryPipeline().plan(
            extraction: duplicate,
            catalog: catalog,
            now: now
        ) {
            pass(&result, hasReason(.duplicate(["existing-1"]), in: reasons), "duplicate requires review")
        } else {
            fail(&result, "duplicate should require manual review")
        }

        let conflict = CaptureExtraction(
            source: .text,
            amountYuanText: "25.00",
            type: .expense,
            dateText: "2026-12-16 12:30",
            merchant: "面馆",
            categoryHint: "交通",
            accountHint: "微信"
        )
        if case .requiresReview(_, _, let reasons, _) = EntryPipeline().plan(
            extraction: conflict,
            catalog: catalog,
            now: now
        ) {
            pass(&result, hasReason(.conflict(["existing-1"]), in: reasons), "conflict requires review")
        } else {
            fail(&result, "conflict should require manual review")
        }
    }

    private static func checkHardErrors(_ result: inout Result) {
        let catalog = catalogWithDefaults()

        let invalidAmount = CaptureExtraction(
            source: .text,
            amountYuanText: "12.345",
            type: .expense,
            dateText: "2026-12-16 12:00"
        )
        if case .needsCorrection(let draft, let validation) = EntryPipeline().plan(
            extraction: invalidAmount,
            catalog: catalog,
            now: now
        ) {
            pass(&result, draft.amountCents == nil, "invalid precision does not round silently")
            pass(&result, validation.errorCodes.contains(.amountInvalid), "invalid amount is hard")
        } else {
            fail(&result, "over-precise amount must be rejected")
        }

        let signConflict = CaptureExtraction(
            source: .text,
            amountYuanText: "-10.00",
            type: .income,
            dateText: "2026-12-16 12:00"
        )
        if case .needsCorrection(_, let validation) = EntryPipeline().plan(
            extraction: signConflict,
            catalog: catalog,
            now: now
        ) {
            pass(&result, validation.errorCodes.contains(.amountSignConflictsWithType), "amount sign validates type")
        } else {
            fail(&result, "negative income must be rejected")
        }

        let future = CaptureExtraction(
            source: .text,
            amountYuanText: "10.00",
            type: .expense,
            dateText: "2026-12-17"
        )
        if case .needsCorrection(_, let validation) = EntryPipeline().plan(
            extraction: future,
            catalog: catalog,
            now: now
        ) {
            pass(&result, validation.errorCodes.contains(.dateInFuture), "future date is hard")
        } else {
            fail(&result, "future date must be rejected")
        }

        let missingType = CaptureExtraction(
            source: .text,
            amountYuanText: "10.00",
            dateText: "2026-12-16 12:00"
        )
        if case .needsCorrection(_, let validation) = EntryPipeline().plan(
            extraction: missingType,
            catalog: catalog,
            now: now
        ) {
            pass(&result, validation.errorCodes.contains(.typeMissing), "missing type is hard")
        } else {
            fail(&result, "missing type must be rejected")
        }
    }

    private static func checkModelBoundary(_ result: inout Result) {
        let extraction = CaptureExtraction(source: .text)
        let labels = Set(Mirror(reflecting: extraction).children.compactMap(\.label))
        pass(&result, !labels.contains("id"), "extraction has no transaction ID")
        pass(&result, !labels.contains("amountCents"), "extraction has no integer cents")
        pass(&result, !labels.contains("total"), "extraction has no statistics")
        pass(&result, EntryAmountParser.positiveCents(fromYuanText: "19.4") == 1940, "yuan parser is exact")
        pass(&result, EntryAmountParser.positiveCents(fromYuanText: "-19.4") == nil, "positive parser rejects sign")
    }

    private static func catalogWithDefaults() -> LedgerCatalog {
        LedgerCatalog(
            currentBookId: "book_daily",
            preferences: CapturePreferences(
                defaultBookId: "book_daily",
                defaultExpenseCategoryId: "exp_food",
                defaultIncomeCategoryId: "inc_salary",
                defaultTransferCategoryId: "trf_default",
                defaultAccountId: "acc_wechat",
                defaultFromAccountId: "acc_cash",
                defaultToAccountId: "acc_card"
            )
        )
    }

    private static func date(_ raw: String) -> Date {
        EntryDateParser.parse(raw, now: Date(timeIntervalSince1970: 0), timeZone: timeZone)?.value
            ?? Date(timeIntervalSince1970: 0)
    }

    private static func hasReason(_ expected: EntryReviewReason, in reasons: [EntryReviewReason]) -> Bool {
        reasons.contains(expected)
    }

    private static func pass(_ result: inout Result, _ condition: Bool, _ name: String) {
        if condition {
            result.passed += 1
        } else {
            result.failed += 1
            result.details.append("FAIL: \(name)")
        }
    }

    private static func fail(_ result: inout Result, _ name: String) {
        result.failed += 1
        result.details.append("FAIL: \(name)")
    }
}
#endif
