import Foundation

@main
struct LedgerStatsHarness {
    static func main() {
        let result = LedgerStatsSelfTest.run()
        print(result)
        exit(result.succeeded ? 0 : 1)
    }
}
