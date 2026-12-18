import Foundation

@main
struct DiagnosticReportHarness {
    static func main() {
        let result = DiagnosticReportSelfTest.run()
        print(result)
        exit(result.succeeded ? 0 : 1)
    }
}
