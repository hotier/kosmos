import Foundation

@main
struct CloudChatHarness {
    static func main() {
        let result = CloudChatSelfTest.run()
        print("Cloud chat self-test: \(result.passed) passed, \(result.failed) failed")
        exit(result.failed == 0 ? 0 : 1)
    }
}
