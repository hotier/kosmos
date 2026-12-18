#if DEBUG
import Foundation

/// 调试桥返回给浏览器的完整 HTTP 响应。
struct DebugBridgeHTTPResponse: Sendable {
    var statusCode: Int
    var headers: [String: String]
    var body: Data

    init(
        statusCode: Int = 200,
        headers: [String: String] = [:],
        body: Data = Data()
    ) {
        self.statusCode = statusCode
        self.headers = headers
        self.body = body
    }

    static func json<Value: Encodable>(
        _ value: Value,
        statusCode: Int = 200
    ) -> DebugBridgeHTTPResponse {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let body = (try? encoder.encode(value)) ?? Data(#"{"error":"encode_failed"}"#.utf8)
        return DebugBridgeHTTPResponse(
            statusCode: statusCode,
            headers: ["Content-Type": "application/json; charset=utf-8"],
            body: body
        )
    }

    static func jsonData(
        _ data: Data,
        statusCode: Int = 200
    ) -> DebugBridgeHTTPResponse {
        DebugBridgeHTTPResponse(
            statusCode: statusCode,
            headers: ["Content-Type": "application/json; charset=utf-8"],
            body: data
        )
    }

    static func html(_ html: String) -> DebugBridgeHTTPResponse {
        DebugBridgeHTTPResponse(
            headers: ["Content-Type": "text/html; charset=utf-8"],
            body: Data(html.utf8)
        )
    }

    static func text(
        _ text: String,
        statusCode: Int = 200
    ) -> DebugBridgeHTTPResponse {
        DebugBridgeHTTPResponse(
            statusCode: statusCode,
            headers: ["Content-Type": "text/plain; charset=utf-8"],
            body: Data(text.utf8)
        )
    }
}

struct DebugBridgeEvent: Sendable {
    var version: UInt64
    var data: Data

    init(version: UInt64, data: Data) {
        self.version = version
        self.data = data
    }
}

/// 由 App 层提供数据；所有闭包固定在 MainActor，便于直接读取 Store 和 UIKit 状态。
struct DebugBridgeHandlers: Sendable {
    /// 已鉴权后的单页调试面板；请保持 HTML 自包含。
    var home: @MainActor @Sendable () -> DebugBridgeHTTPResponse
    /// 公开的最小存活探针，只应包含 ok、服务名和版本，不含设备或账本信息。
    var health: @MainActor @Sendable () -> DebugBridgeHTTPResponse
    var state: @MainActor @Sendable () -> DebugBridgeHTTPResponse
    /// `includeRaw == true` 只由显式查询参数 `raw=1` 触发。
    var logs: @MainActor @Sendable (_ sinceMilliseconds: Int64?, _ includeRaw: Bool) -> DebugBridgeHTTPResponse
    /// `includeRaw == true` 只由显式查询参数 `raw=1` 触发。
    var telemetry: @MainActor @Sendable (_ includeRaw: Bool) -> DebugBridgeHTTPResponse
    var screenJPEG: @MainActor @Sendable () async -> DebugBridgeHTTPResponse
    var event: (@MainActor @Sendable (_ sinceVersion: UInt64) -> DebugBridgeEvent?)?

    init(
        home: @escaping @MainActor @Sendable () -> DebugBridgeHTTPResponse,
        health: @escaping @MainActor @Sendable () -> DebugBridgeHTTPResponse,
        state: @escaping @MainActor @Sendable () -> DebugBridgeHTTPResponse,
        logs: @escaping @MainActor @Sendable (
            _ sinceMilliseconds: Int64?,
            _ includeRaw: Bool
        ) -> DebugBridgeHTTPResponse,
        telemetry: @escaping @MainActor @Sendable (_ includeRaw: Bool) -> DebugBridgeHTTPResponse,
        screenJPEG: @escaping @MainActor @Sendable () async -> DebugBridgeHTTPResponse,
        event: (@MainActor @Sendable (_ sinceVersion: UInt64) -> DebugBridgeEvent?)? = nil
    ) {
        self.home = home
        self.health = health
        self.state = state
        self.logs = logs
        self.telemetry = telemetry
        self.screenJPEG = screenJPEG
        self.event = event
    }
}

/// 启动成功后实际绑定的端口和本次会话令牌。
struct DebugBridgeEndpoint: Equatable, Sendable {
    let port: UInt16
    let token: String

    var origin: String {
        "http://127.0.0.1:\(port)"
    }

    var url: URL {
        URL(string: "\(origin)/")!
    }

    func iproxyCommand(udid: String? = nil) -> String {
        if let udid, !udid.isEmpty {
            return "iproxy -s 127.0.0.1 -u \(udid) \(port):\(port)"
        }
        return "iproxy -s 127.0.0.1 \(port):\(port)"
    }
}
#endif
