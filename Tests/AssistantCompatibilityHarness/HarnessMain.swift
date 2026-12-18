import Foundation

@main
struct AssistantCompatibilityHarness {
    static func main() {
        let result = LegacyCompatibilitySelfTest.run()
        print(result)
        exit(result.succeeded ? 0 : 1)
    }
}
