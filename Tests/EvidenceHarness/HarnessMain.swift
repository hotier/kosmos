import Foundation

@main
struct EvidenceHarness {
    static func main() {
        let result = EvidenceSelfTest.run()
        print(result)
        exit(result.failed == 0 ? 0 : 1)
    }
}
