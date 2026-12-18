import Foundation

@main
struct DebugBridgeHarness {
    static func main() async {
        let result = await DebugBridgeSelfTest.run()
        print("Debug bridge self-test: \(result.passed) passed, \(result.failed) failed")
        exit(result.failed == 0 ? 0 : 1)
    }
}
