import Foundation

@main
struct QuickAddInboxHarness {
    static func main() async {
        let arguments = Array(CommandLine.arguments.dropFirst())
        if let mode = arguments.first, mode.hasPrefix("--child-") {
            exit(InboxHarnessChild.run(arguments))
        }

        let result = await QuickAddInboxSelfTest.run()
        print(result)
        exit(result.succeeded ? 0 : 1)
    }
}
