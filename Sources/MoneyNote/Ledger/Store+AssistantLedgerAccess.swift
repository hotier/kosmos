import Foundation

@MainActor
extension Store: AssistantLedgerAccess {
    var currentBookName: String { currentBook.name }
}
