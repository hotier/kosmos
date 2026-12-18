import Foundation

@main
struct ModelDownloadQueueHarness {
    static func main() {
        let result = ModelDownloadQueueSelfTest.run()
        print("Model download queue self-test: \(result.passed) passed, \(result.failed) failed")
        exit(result.failed == 0 ? 0 : 1)
    }
}
