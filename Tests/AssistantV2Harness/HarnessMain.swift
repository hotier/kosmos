import Foundation

@main
struct AssistantV2Harness {
    static func main() {
        let result = AssistantV2SelfTest.run()
        print(result)
        exit(result.succeeded ? 0 : 1)
    }
}
