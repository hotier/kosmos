import Foundation

enum DiagCategory {
    case app
    case data
    case ai
    case error
}

enum DiagLevel {
    case info
    case warn
    case error
}

func diagLog(
    _ tag: String,
    _ message: String,
    category: DiagCategory = .app,
    level: DiagLevel = .info
) {}
