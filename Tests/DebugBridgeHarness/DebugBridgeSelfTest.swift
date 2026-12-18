import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

enum DebugBridgeSelfTest {
    struct Result {
        var passed = 0
        var failed = 0

        mutating func check(_ condition: Bool, _ message: String) {
            if condition {
                passed += 1
            } else {
                failed += 1
                print("FAIL: \(message)")
            }
        }
    }

    private struct HealthProbe: Codable, Equatable {
        let ok: Bool
        let service: String
        let version: String
    }

    private struct StateProbe: Codable, Equatable {
        let revision: Int
        let page: String
        let hasUnsavedChanges: Bool
    }

    private struct LogsProbe: Codable, Equatable {
        let since: Int64?
        let includeRaw: Bool
    }

    private struct TelemetryProbe: Codable, Equatable {
        let includeRaw: Bool
    }

    private struct EventProbe: Codable, Equatable {
        let receivedSince: UInt64
        let version: UInt64
    }

    private struct HTTPResponse {
        let statusCode: Int
        let headers: [String: String]
        let body: Data

        func header(_ name: String) -> String? {
            headers[name.lowercased()]
        }
    }

    private enum ClientFailure: Error {
        case socketCreation(Int32)
        case connect(Int32)
        case send(Int32)
        case receive(Int32)
        case timedOut
        case malformedResponse
        case unexpectedEOF
        case responseTooLarge
    }

    static func run() async -> Result {
        var result = Result()
        let handlers = DebugBridgeHandlers(
            home: {
                .html("<!doctype html><html><body><h1 id=\"panel\">debug-panel-ready</h1></body></html>")
            },
            health: {
                .json(HealthProbe(
                    ok: true,
                    service: "money-note-debug-bridge",
                    version: "harness"
                ))
            },
            state: {
                .json(StateProbe(
                    revision: 42,
                    page: "assistant",
                    hasUnsavedChanges: true
                ))
            },
            logs: { since, includeRaw in
                .json(LogsProbe(since: since, includeRaw: includeRaw))
            },
            telemetry: { includeRaw in
                .json(TelemetryProbe(includeRaw: includeRaw))
            },
            screenJPEG: {
                DebugBridgeHTTPResponse(
                    headers: ["Content-Type": "image/jpeg"],
                    body: Data(Self.jpeGSample)
                )
            },
            event: { sinceVersion in
                let nextVersion = sinceVersion + 1
                let payload = EventProbe(
                    receivedSince: sinceVersion,
                    version: nextVersion
                )
                let data = (try? JSONEncoder().encode(payload)) ?? Data()
                return DebugBridgeEvent(version: nextVersion, data: data)
            }
        )
        let server = DebugBridgeServer(handlers: handlers, preferredPort: 0)

        let endpoint: DebugBridgeEndpoint
        do {
            endpoint = try server.start()
        } catch {
            result.check(false, "调试桥应能绑定本机临时端口: \(error.localizedDescription)")
            return result
        }

        let port = endpoint.port
        let reusableToken = endpoint.token
        result.check(port > 0, "应返回实际监听端口")
        result.check(
            endpoint.origin == "http://127.0.0.1:\(port)",
            "origin 必须仅指向 IPv4 loopback"
        )
        result.check(server.endpoint == endpoint, "server.endpoint 应与启动结果一致")
        let probeDescriptor = try? connectToLoopback(port: port)
        if let probeDescriptor {
            close(probeDescriptor)
        }
        result.check(
            probeDescriptor != nil,
            "应可通过 127.0.0.1 建立 TCP 连接"
        )
        #if os(Linux)
        result.check(
            isListeningOnIPv4Loopback(port: port),
            "Linux /proc/net/tcp 中监听地址必须为 0100007F（127.0.0.1）"
        )
        #endif

        await verifyPublicAndProtectedRoutes(endpoint, result: &result)
        await verifySessionAndReadOnlyRoutes(endpoint, result: &result)
        await verifyServerSideEvents(endpoint, result: &result)
        await verifyStop(
            server: server,
            port: port,
            token: reusableToken,
            result: &result
        )
        await verifyRestartTokenSemantics(
            server: server,
            originalToken: reusableToken,
            result: &result
        )
        return result
    }

    private static let jpeGSample: [UInt8] = [
        0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46,
        0x49, 0x46, 0x00, 0x01, 0xFF, 0xD9,
    ]

    private static func verifyPublicAndProtectedRoutes(
        _ endpoint: DebugBridgeEndpoint,
        result: inout Result
    ) async {
        do {
            let health = try request(port: endpoint.port, path: "/api/health")
            let decoded = try JSONDecoder().decode(HealthProbe.self, from: health.body)
            result.check(health.statusCode == 200, "/api/health 应公开返回 200")
            result.check(
                decoded == HealthProbe(
                    ok: true,
                    service: "money-note-debug-bridge",
                    version: "harness"
                ),
                "/api/health 应返回最小健康信息"
            )
            result.check(
                health.header("set-cookie") == nil,
                "/api/health 不应设置会话 Cookie"
            )

            let unauthorizedState = try request(port: endpoint.port, path: "/api/state")
            result.check(
                unauthorizedState.statusCode == 401,
                "未鉴权 /api/state 必须返回 401"
            )

            let queryTokenState = try request(
                port: endpoint.port,
                path: "/api/state?token=\(endpoint.token)"
            )
            result.check(
                queryTokenState.statusCode == 401,
                "URL 查询参数令牌不得通过 API 鉴权"
            )

            let queryTokenRoot = try request(
                port: endpoint.port,
                path: "/?token=\(endpoint.token)"
            )
            let loginBody = String(data: queryTokenRoot.body, encoding: .utf8) ?? ""
            result.check(
                queryTokenRoot.statusCode == 200
                    && loginBody.contains("MoneyNote 调试桥")
                    && !loginBody.contains("debug-panel-ready"),
                "URL 查询参数令牌不得直接进入已鉴权面板"
            )
        } catch {
            result.check(false, "公开/未鉴权路由请求失败: \(error)")
        }
    }

    private static func verifySessionAndReadOnlyRoutes(
        _ endpoint: DebugBridgeEndpoint,
        result: inout Result
    ) async {
        do {
            let invalidLogin = try request(
                port: endpoint.port,
                method: "POST",
                path: "/session",
                headers: ["Content-Type": "application/x-www-form-urlencoded"],
                body: Data("token=invalid".utf8)
            )
            result.check(
                invalidLogin.statusCode == 401,
                "错误令牌登录必须返回 401"
            )

            let loginBody = Data("token=\(endpoint.token)".utf8)
            let login = try request(
                port: endpoint.port,
                method: "POST",
                path: "/session",
                headers: ["Content-Type": "application/x-www-form-urlencoded"],
                body: loginBody
            )
            let setCookie = login.header("set-cookie") ?? ""
            result.check(login.statusCode == 302, "表单登录应返回 302")
            result.check(login.header("location") == "/", "表单登录应跳转到 /")
            result.check(
                setCookie.hasPrefix("DebugBridgeSession="),
                "登录应设置调试会话 Cookie"
            )
            result.check(
                setCookie.contains("HttpOnly") && setCookie.contains("SameSite=Strict"),
                "会话 Cookie 应带 HttpOnly 和 SameSite=Strict"
            )
            guard let cookie = setCookie.split(separator: ";", maxSplits: 1).first
                .map(String.init), !cookie.isEmpty else {
                result.check(false, "无法提取会话 Cookie")
                return
            }

            let panel = try request(
                port: endpoint.port,
                path: "/",
                headers: ["Cookie": cookie]
            )
            let panelBody = String(data: panel.body, encoding: .utf8) ?? ""
            result.check(panel.statusCode == 200, "Cookie 应可访问已鉴权首页")
            result.check(
                panelBody.contains("debug-panel-ready"),
                "已鉴权首页应返回面板 HTML"
            )
            result.check(
                panel.header("content-security-policy")?.contains("default-src 'none'") == true,
                "HTML 面板应带严格 CSP"
            )

            let state = try request(
                port: endpoint.port,
                path: "/api/state",
                headers: ["Cookie": cookie]
            )
            let decodedState = try JSONDecoder().decode(StateProbe.self, from: state.body)
            result.check(state.statusCode == 200, "Cookie 应可读取 /api/state")
            result.check(
                decodedState == StateProbe(
                    revision: 42,
                    page: "assistant",
                    hasUnsavedChanges: true
                ),
                "/api/state 应透传状态快照"
            )

            let rawLogs = try request(
                port: endpoint.port,
                path: "/api/logs?since=12345&raw=1",
                headers: ["Authorization": "Bearer \(endpoint.token)"]
            )
            let decodedRawLogs = try JSONDecoder().decode(LogsProbe.self, from: rawLogs.body)
            result.check(rawLogs.statusCode == 200, "Bearer 应可读取 /api/logs")
            result.check(
                decodedRawLogs == LogsProbe(since: 12_345, includeRaw: true),
                "/api/logs 应透传 since 和 raw=1"
            )

            let summaryLogs = try request(
                port: endpoint.port,
                path: "/api/logs",
                headers: ["Cookie": cookie]
            )
            let decodedSummaryLogs = try JSONDecoder().decode(
                LogsProbe.self,
                from: summaryLogs.body
            )
            result.check(
                decodedSummaryLogs == LogsProbe(since: nil, includeRaw: false),
                "/api/logs 默认应返回摘要模式"
            )

            let rawTelemetry = try request(
                port: endpoint.port,
                path: "/api/telemetry?raw=1",
                headers: ["Cookie": cookie]
            )
            result.check(
                try JSONDecoder().decode(TelemetryProbe.self, from: rawTelemetry.body)
                    == TelemetryProbe(includeRaw: true),
                "/api/telemetry 应透传 raw=1"
            )

            let summaryTelemetry = try request(
                port: endpoint.port,
                path: "/api/telemetry",
                headers: ["Authorization": "Bearer \(endpoint.token)"]
            )
            result.check(
                try JSONDecoder().decode(TelemetryProbe.self, from: summaryTelemetry.body)
                    == TelemetryProbe(includeRaw: false),
                "/api/telemetry 默认应返回安全摘要"
            )

            let screen = try request(
                port: endpoint.port,
                path: "/api/screen.jpg",
                headers: ["Cookie": cookie]
            )
            result.check(screen.statusCode == 200, "/api/screen.jpg 应返回 200")
            result.check(
                screen.header("content-type")?.lowercased().hasPrefix("image/jpeg") == true,
                "/api/screen.jpg 应使用 image/jpeg"
            )
            result.check(
                screen.body == Data(jpeGSample),
                "/api/screen.jpg 应逐字节返回截图数据"
            )
            result.check(
                screen.header("cache-control") == "no-store",
                "截图响应不得缓存"
            )
        } catch {
            result.check(false, "鉴权/只读路由请求失败: \(error)")
        }
    }

    private static func verifyServerSideEvents(
        _ endpoint: DebugBridgeEndpoint,
        result: inout Result
    ) async {
        do {
            let capture = try requestSSE(
                port: endpoint.port,
                path: "/api/events?since=7",
                headers: [
                    "Authorization": "Bearer \(endpoint.token)",
                    "Last-Event-ID": "41",
                ]
            )
            result.check(capture.statusCode == 200, "SSE 鉴权请求应返回 200")
            result.check(
                capture.headers["content-type"]?.hasPrefix("text/event-stream") == true,
                "SSE 应使用 text/event-stream"
            )
            result.check(
                capture.eventBlock.contains("id: 42"),
                "Last-Event-ID 应优先于查询参数 since"
            )
            result.check(
                capture.eventBlock.contains("event: update"),
                "SSE 应发送 update 事件"
            )
            let dataLine = capture.eventBlock
                .split(whereSeparator: \.isNewline)
                .first { $0.hasPrefix("data:") }
                .map { String($0.dropFirst(5)).trimmingCharacters(in: .whitespaces) }
            let event = dataLine
                .flatMap { $0.data(using: .utf8) }
                .flatMap { try? JSONDecoder().decode(EventProbe.self, from: $0) }
            result.check(
                event == EventProbe(receivedSince: 41, version: 42),
                "SSE data 应携带版本和收到的 since"
            )
        } catch {
            result.check(false, "SSE 请求失败: \(error)")
        }
    }

    private static func verifyStop(
        server: DebugBridgeServer,
        port: UInt16,
        token: String? = nil,
        result: inout Result
    ) async {
        var activeStreamDescriptor: Int32?
        do {
            let stream = try requestSSE(
                port: port,
                path: "/api/events?since=0",
                headers: ["Authorization": "Bearer \(token ?? "")"],
                retainConnection: true
            )
            activeStreamDescriptor = stream.descriptor
            result.check(stream.statusCode == 200, "stop 前应建立一条活动 SSE 连接")
        } catch {
            result.check(false, "建立 stop 前活动 SSE 连接失败: \(error)")
        }

        server.stop()
        result.check(server.endpoint == nil, "stop 后应清空 endpoint")

        if let descriptor = activeStreamDescriptor {
            defer { close(descriptor) }
            var streamInvalidated = false
            for _ in 0..<4 {
                do {
                    guard let chunk = try receiveChunk(descriptor: descriptor) else {
                        streamInvalidated = true
                        break
                    }
                    if chunk.isEmpty {
                        streamInvalidated = true
                        break
                    }
                } catch ClientFailure.receive(let code)
                    where code == ECONNRESET || code == EPIPE || code == ENOTCONN {
                    streamInvalidated = true
                    break
                } catch {
                    break
                }
            }
            result.check(
                streamInvalidated,
                "stop 后原有 SSE 连接必须被关闭"
            )
        }

        var closed = false
        var rejected = false
        var observedUnexpectedStatus: Int?
        for _ in 0..<40 {
            do {
                let response = try request(port: port, path: "/api/state")
                if response.statusCode == 401 {
                    rejected = true
                    break
                }
                observedUnexpectedStatus = response.statusCode
            } catch ClientFailure.connect(let code) where code == ECONNREFUSED {
                closed = true
                break
            } catch ClientFailure.connect {
                try? await Task.sleep(nanoseconds: 50_000_000)
            } catch {
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
        }
        result.check(
            closed || rejected,
            "stop 后端口应关闭或旧请求返回 401"
                + (observedUnexpectedStatus.map { "（实际 \($0)）" } ?? "")
        )
    }

    private static func verifyRestartTokenSemantics(
        server: DebugBridgeServer,
        originalToken: String,
        result: inout Result
    ) async {
        defer { server.stop() }

        do {
            let reusedEndpoint = try server.start(token: originalToken)
            result.check(
                reusedEndpoint.token == originalToken,
                "显式传入合法 token 时重启应复用同一令牌"
            )

            let reusedLogin = try formLogin(
                port: reusedEndpoint.port,
                token: originalToken
            )
            result.check(
                reusedLogin.response.statusCode == 302 && reusedLogin.cookie != nil,
                "stop 后复用原 token 应可重新登录"
            )
            if let cookie = reusedLogin.cookie {
                let state = try request(
                    port: reusedEndpoint.port,
                    path: "/api/state",
                    headers: ["Cookie": cookie]
                )
                result.check(
                    state.statusCode == 200,
                    "同 token 重启建立的新会话应可读取状态"
                )
            }

            server.stop()
            let rotatedEndpoint = try server.start()
            result.check(
                rotatedEndpoint.token != originalToken,
                "不传 token 重启时必须轮换到新令牌"
            )
            result.check(
                isValidHexToken(rotatedEndpoint.token),
                "默认生成的令牌应为合法 64 位十六进制字符串"
            )

            let staleLogin = try formLogin(
                port: rotatedEndpoint.port,
                token: originalToken
            )
            result.check(
                staleLogin.response.statusCode == 401,
                "默认轮换后旧 token 必须立即失效"
            )

            if let reusedCookie = reusedLogin.cookie {
                let staleCookie = try request(
                    port: rotatedEndpoint.port,
                    path: "/api/state",
                    headers: ["Cookie": reusedCookie]
                )
                result.check(
                    staleCookie.statusCode == 401,
                    "默认轮换后上一轮会话 Cookie 必须失效"
                )
            }

            let freshLogin = try formLogin(
                port: rotatedEndpoint.port,
                token: rotatedEndpoint.token
            )
            result.check(
                freshLogin.response.statusCode == 302 && freshLogin.cookie != nil,
                "轮换后的新 token 应可正常登录"
            )

            server.stop()
            result.check(
                server.endpoint == nil,
                "轮换测试结束时服务应停止"
            )
            do {
                _ = try server.start(token: String(repeating: "z", count: 64))
                result.check(false, "非十六进制复用 token 必须被拒绝")
                server.stop()
            } catch DebugBridgeServerError.invalidReuseToken {
                result.check(
                    server.endpoint == nil,
                    "拒绝非法复用 token 后不得留下监听中的服务"
                )
            } catch {
                result.check(false, "非法复用 token 应抛出 invalidReuseToken: \(error)")
            }
        } catch {
            result.check(false, "token 复用/轮换测试失败: \(error)")
        }
    }

    private static func formLogin(
        port: UInt16,
        token: String
    ) throws -> (response: HTTPResponse, cookie: String?) {
        let response = try request(
            port: port,
            method: "POST",
            path: "/session",
            headers: ["Content-Type": "application/x-www-form-urlencoded"],
            body: Data("token=\(token)".utf8)
        )
        let setCookie = response.header("set-cookie") ?? ""
        let cookie = setCookie
            .split(separator: ";", maxSplits: 1)
            .first
            .map(String.init)
        return (response, cookie?.isEmpty == false ? cookie : nil)
    }

    private static func isValidHexToken(_ token: String) -> Bool {
        let bytes = Array(token.utf8)
        return bytes.count == 64 && bytes.allSatisfy { byte in
            (byte >= 48 && byte <= 57)
                || (byte >= 65 && byte <= 70)
                || (byte >= 97 && byte <= 102)
        }
    }

    private static func request(
        port: UInt16,
        method: String = "GET",
        path: String,
        headers: [String: String] = [:],
        body: Data = Data()
    ) throws -> HTTPResponse {
        let descriptor = try connectToLoopback(port: port)
        defer { close(descriptor) }

        var head = "\(method) \(path) HTTP/1.1\r\n"
        head += "Host: 127.0.0.1:\(port)\r\n"
        head += "Connection: close\r\n"
        for (name, value) in headers.sorted(by: { $0.key < $1.key }) {
            head += "\(name): \(value)\r\n"
        }
        if !body.isEmpty || method == "POST" {
            head += "Content-Length: \(body.count)\r\n"
        }
        head += "\r\n"
        var payload = Data(head.utf8)
        payload.append(body)
        try writeAll(payload, descriptor: descriptor)

        var response = Data()
        while let chunk = try receiveChunk(descriptor: descriptor) {
            response.append(chunk)
            guard response.count <= 2 * 1_024 * 1_024 else {
                throw ClientFailure.responseTooLarge
            }
        }
        return try parseResponse(response)
    }

    private static func requestSSE(
        port: UInt16,
        path: String,
        headers: [String: String],
        retainConnection: Bool = false
    ) throws -> (
        descriptor: Int32,
        statusCode: Int,
        headers: [String: String],
        eventBlock: String
    ) {
        let descriptor = try connectToLoopback(port: port)
        var closeOnReturn = true
        defer {
            if closeOnReturn { close(descriptor) }
        }

        var head = "GET \(path) HTTP/1.1\r\n"
        head += "Host: 127.0.0.1:\(port)\r\n"
        for (name, value) in headers.sorted(by: { $0.key < $1.key }) {
            head += "\(name): \(value)\r\n"
        }
        head += "\r\n"
        try writeAll(Data(head.utf8), descriptor: descriptor)

        var buffer = Data()
        let headerSeparator = Data("\r\n\r\n".utf8)
        var headerRange: Range<Data.Index>?
        while headerRange == nil {
            guard let chunk = try receiveChunk(descriptor: descriptor) else {
                throw ClientFailure.unexpectedEOF
            }
            buffer.append(chunk)
            guard buffer.count <= 256 * 1_024 else {
                throw ClientFailure.responseTooLarge
            }
            headerRange = buffer.range(of: headerSeparator)
        }
        guard let headerRange else {
            throw ClientFailure.malformedResponse
        }
        let headData = Data(buffer[..<headerRange.lowerBound])
        guard let headText = String(data: headData, encoding: .utf8) else {
            throw ClientFailure.malformedResponse
        }
        let lines = headText.components(separatedBy: "\r\n")
        guard let statusLine = lines.first else {
            throw ClientFailure.malformedResponse
        }
        let statusParts = statusLine.split(separator: " ")
        guard statusParts.count >= 2, let statusCode = Int(statusParts[1]) else {
            throw ClientFailure.malformedResponse
        }
        var parsedHeaders: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            parsedHeaders[line[..<colon].lowercased()] = line[line.index(after: colon)...]
                .trimmingCharacters(in: .whitespaces)
        }

        let eventSeparator = Data("\n\n".utf8)
        var bodyStart = headerRange.upperBound
        var eventRange = buffer.range(
            of: eventSeparator,
            options: [],
            in: bodyStart..<buffer.endIndex
        )
        while eventRange == nil {
            guard let chunk = try receiveChunk(descriptor: descriptor) else {
                throw ClientFailure.unexpectedEOF
            }
            buffer.append(chunk)
            guard buffer.count <= 256 * 1_024 else {
                throw ClientFailure.responseTooLarge
            }
            bodyStart = headerRange.upperBound
            eventRange = buffer.range(
                of: eventSeparator,
                options: [],
                in: bodyStart..<buffer.endIndex
            )
        }
        guard let eventRange,
              let eventBlock = String(
                data: Data(buffer[bodyStart..<eventRange.upperBound]),
                encoding: .utf8
              ) else {
            throw ClientFailure.malformedResponse
        }
        closeOnReturn = !retainConnection
        return (descriptor, statusCode, parsedHeaders, eventBlock)
    }

    private static func parseResponse(_ data: Data) throws -> HTTPResponse {
        let separator = Data("\r\n\r\n".utf8)
        guard let range = data.range(of: separator),
              let head = String(data: Data(data[..<range.lowerBound]), encoding: .utf8) else {
            throw ClientFailure.malformedResponse
        }
        let lines = head.components(separatedBy: "\r\n")
        guard let statusLine = lines.first else {
            throw ClientFailure.malformedResponse
        }
        let statusParts = statusLine.split(separator: " ")
        guard statusParts.count >= 2, let statusCode = Int(statusParts[1]) else {
            throw ClientFailure.malformedResponse
        }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...]
                .trimmingCharacters(in: .whitespaces)
            headers[name] = value
        }
        return HTTPResponse(
            statusCode: statusCode,
            headers: headers,
            body: Data(data[range.upperBound...])
        )
    }

    private static func connectToLoopback(port: UInt16) throws -> Int32 {
        #if canImport(Darwin)
        let streamType = SOCK_STREAM
        #else
        let streamType = Int32(SOCK_STREAM.rawValue)
        #endif
        let descriptor = socket(AF_INET, streamType, 0)
        guard descriptor >= 0 else {
            throw ClientFailure.socketCreation(errno)
        }

        var timeout = timeval()
        timeout.tv_sec = 4
        timeout.tv_usec = 0
        let timeoutLength = socklen_t(MemoryLayout<timeval>.size)
        _ = withUnsafePointer(to: &timeout) {
            setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, $0, timeoutLength)
        }
        _ = withUnsafePointer(to: &timeout) {
            setsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, $0, timeoutLength)
        }
        #if canImport(Darwin)
        var noSignalPipe: Int32 = 1
        _ = withUnsafePointer(to: &noSignalPipe) {
            setsockopt(
                descriptor,
                SOL_SOCKET,
                SO_NOSIGPIPE,
                $0,
                socklen_t(MemoryLayout<Int32>.size)
            )
        }
        #endif

        var address = sockaddr_in()
        #if canImport(Darwin)
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        #endif
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        _ = "127.0.0.1".withCString { inet_pton(AF_INET, $0, &address.sin_addr) }
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(
                    descriptor,
                    $0,
                    socklen_t(MemoryLayout<sockaddr_in>.size)
                )
            }
        }
        guard result == 0 else {
            let code = errno
            close(descriptor)
            throw ClientFailure.connect(code)
        }
        return descriptor
    }

    private static func receiveChunk(descriptor: Int32) throws -> Data? {
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while true {
            let count = buffer.withUnsafeMutableBytes {
                recv(descriptor, $0.baseAddress, $0.count, 0)
            }
            if count > 0 {
                return Data(buffer.prefix(count))
            }
            if count == 0 {
                return nil
            }
            if errno == EINTR { continue }
            if errno == EAGAIN || errno == EWOULDBLOCK {
                throw ClientFailure.timedOut
            }
            throw ClientFailure.receive(errno)
        }
    }

    private static func writeAll(_ data: Data, descriptor: Int32) throws {
        try data.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.bindMemory(to: UInt8.self).baseAddress else {
                return
            }
            var offset = 0
            while offset < rawBuffer.count {
                #if canImport(Darwin)
                let flags: Int32 = 0
                #else
                let flags = Int32(MSG_NOSIGNAL)
                #endif
                let sent = send(
                    descriptor,
                    baseAddress.advanced(by: offset),
                    rawBuffer.count - offset,
                    flags
                )
                if sent > 0 {
                    offset += sent
                    continue
                }
                if sent < 0 && errno == EINTR { continue }
                if sent < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) {
                    throw ClientFailure.timedOut
                }
                throw ClientFailure.send(errno)
            }
        }
    }

    #if os(Linux)
    private static func isListeningOnIPv4Loopback(port: UInt16) -> Bool {
        guard let contents = try? String(contentsOfFile: "/proc/net/tcp", encoding: .utf8) else {
            return false
        }
        let expectedAddress = "0100007F:" + String(format: "%04X", Int(port))
        for line in contents.split(whereSeparator: \.isNewline).dropFirst() {
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard fields.count > 3 else { continue }
            if fields[1] == Substring(expectedAddress), fields[3] == "0A" {
                return true
            }
        }
        return false
    }
    #endif
}
