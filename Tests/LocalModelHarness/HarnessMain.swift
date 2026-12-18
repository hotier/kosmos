import Foundation

@main
struct LocalModelHarness {
    static func main() {
        let result = LocalModelSelfTest.run()
        print("Local model self-test: \(result.passed) passed, \(result.failed) failed")
        exit(result.failed == 0 ? 0 : 1)
    }
}
