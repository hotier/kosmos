import Foundation

@MainActor
protocol EntryCatalogAccess: EntryCommitLedgerAccess {
    var entryCatalog: LedgerCatalog { get }
}

@MainActor
extension Store: EntryCatalogAccess {
    var entryCatalog: LedgerCatalog {
        return LedgerCatalog(
            books: books,
            categories: categories,
            accounts: accounts,
            transactions: transactions,
            currentBookId: currentBookId,
            preferences: CapturePreferences(
                defaultBookId: currentBookId,
                defaultExpenseCategoryId: settings.defaultExpenseCategoryId,
                defaultIncomeCategoryId: settings.defaultIncomeCategoryId,
                defaultTransferCategoryId: settings.defaultTransferCategoryId,
                defaultAccountId: settings.defaultAccountId,
                defaultFromAccountId: settings.defaultFromAccountId,
                defaultToAccountId: settings.defaultToAccountId,
                savedMerchantPreferences: []
            )
        )
    }
}
