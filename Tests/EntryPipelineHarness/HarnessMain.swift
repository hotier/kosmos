import Foundation

@main
struct EntryPipelineHarness {
    static func main() async {
        let pipeline = EntryPipelineSelfTest.run()
        print(pipeline)
        let persistence = await PersistenceSelfTest.run()
        print(persistence)
        let failed = pipeline.failed + persistence.failed
        let passed = pipeline.passed + persistence.passed
        print("Total: \(passed) passed, \(failed) failed")
        exit(failed == 0 ? 0 : 1)
    }
}
