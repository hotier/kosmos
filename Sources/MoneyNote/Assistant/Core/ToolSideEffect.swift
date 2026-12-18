/// 操作副作用级别：决定确认强度，避免写操作被模型静默执行。
enum ToolSideEffect: String, Codable, Sendable {
    case read
    case write
    case destructive
}
