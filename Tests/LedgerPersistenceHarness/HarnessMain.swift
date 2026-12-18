import Foundation

@main
struct LedgerPersistenceHarness {
    static func main() {
        let result = LedgerPersistenceSelfTest.run()
        print(result)
        exit(result.succeeded ? 0 : 1)
    }
}
