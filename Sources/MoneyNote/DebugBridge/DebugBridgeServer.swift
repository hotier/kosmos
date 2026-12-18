#if DEBUG
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

enum DebugBridgeServerError: Error, LocalizedError {
    case allPortsUnavailable(preferredPort: UInt16, lastErrno: Int32)
    case invalidReuseToken

    var errorDescription: String? {
        switch self {
        case let .allPortsUnavailable(preferredPort, lastErrno):
            return "无法绑定 127.0.0.1:\(preferredPort) 附近的端口（errno \(lastErrno)）。"
        case .invalidReuseToken:
            return "调试桥复用令牌必须是 64 位十六进制字符串。"
        }
    }
}

/// Debug-only、只读、绑定设备 loopback 的 HTTP/SSE 调试桥。
final class DebugBridgeServer: @unchecked Sendable {
    private final class WeakServerReference: @unchecked Sendable {
        weak var value: DebugBridgeServer?

        init(_ value: DebugBridgeServer) {
            self.value = value
        }
    }

    private struct RuntimeState {
        var running = false
        var generation: UInt64 = 0
        var endpoint: DebugBridgeEndpoint?
        var sessionSecret = ""
        var activeConnections: [Int32: UInt64] = [:]
        var runTask: Task<Void, Never>?
    }

    private enum ReadFailure: Error {
        case connectionClosed
        case timedOut
        case malformed(String)
        case headersTooLarge
        case bodyTooLarge
    }

    private struct Request {
        let method: String
        let path: String
        let query: [String: String]
        let headers: [String: String]
        let body: Data
    }

    private enum RouteResult {
        case response(DebugBridgeHTTPResponse)
        case eventStream(sinceVersion: UInt64)
    }

    private let handlers: DebugBridgeHandlers
    private let preferredPort: UInt16
    private let portSearchCount: Int
    private let lock = NSLock()
    private let lifecycleLock = NSLock()
    private var state = RuntimeState()

    private let maximumHeaderBytes = 16 * 1_024
    private let maximumBodyBytes = 16 * 1_024
    private let maximumConnections = 16
    private let requestTimeoutSeconds = 10
    private let eventPollNanoseconds: UInt64 = 500_000_000
    private let eventHeartbeatInterval: TimeInterval = 15
    private let eventStreamLifetime: TimeInterval = 60

    init(
        handlers: DebugBridgeHandlers,
        preferredPort: UInt16 = 8_765,
        portSearchCount: Int = 20
    ) {
        self.handlers = handlers
        self.preferredPort = preferredPort
        self.portSearchCount = max(portSearchCount, 1)
    }

    var endpoint: DebugBridgeEndpoint? {
        lock.lock()
        defer { lock.unlock() }
        return state.endpoint
    }

    /// 启动服务；端口冲突时自动向后尝试，返回实际端口和本次会话令牌。
    /// 传入合法的 64 位 hex `token` 时可跨前后台复用；不传则每次启动轮换。
    func start(token reuseToken: String? = nil) throws -> DebugBridgeEndpoint {
        if let reuseToken, !Self.isValidHexToken(reuseToken) {
            throw DebugBridgeServerError.invalidReuseToken
        }

        lifecycleLock.lock()
        defer { lifecycleLock.unlock() }

        lock.lock()
        if state.running, let endpoint = state.endpoint {
            lock.unlock()
            return endpoint
        }
        lock.unlock()

        let candidates = candidatePorts()
        var lastErrno = EADDRNOTAVAIL
        for port in candidates {
            do {
                let (listener, actualPort) = try makeListener(preferredPort: port)
                let token = reuseToken ?? Self.randomHex(byteCount: 32)
                let sessionSecret = Self.randomHex(byteCount: 32)
                let endpoint = DebugBridgeEndpoint(port: actualPort, token: token)

                lock.lock()
                state.generation &+= 1
                let generation = state.generation
                state.running = true
                state.endpoint = endpoint
                state.sessionSecret = sessionSecret
                state.activeConnections.removeAll(keepingCapacity: true)
                let weakReference = WeakServerReference(self)
                let task = Task.detached(priority: .utility) {
                    await Self.acceptLoop(
                        weakReference: weakReference,
                        listener: listener,
                        generation: generation
                    )
                }
                state.runTask = task
                lock.unlock()
                return endpoint
            } catch let error as DebugBridgeServerError {
                switch error {
                case let .allPortsUnavailable(_, code):
                    lastErrno = code
                case .invalidReuseToken:
                    throw error
                }
            } catch {
                lastErrno = errno
            }
        }
        throw DebugBridgeServerError.allPortsUnavailable(
            preferredPort: preferredPort,
            lastErrno: lastErrno
        )
    }

    /// 停止监听并断开现有连接；令牌随本次会话一起失效。
    func stop() {
        lifecycleLock.lock()
        defer { lifecycleLock.unlock() }

        lock.lock()
        let task = state.runTask
        let descriptors = Array(state.activeConnections.keys)
        state.running = false
        state.generation &+= 1
        state.endpoint = nil
        state.sessionSecret = ""
        state.runTask = nil
        state.activeConnections.removeAll(keepingCapacity: false)
        lock.unlock()

        task?.cancel()
        for descriptor in descriptors {
            _ = shutdown(descriptor, Int32(SHUT_RDWR))
        }
    }

    deinit {
        stop()
    }

    private func candidatePorts() -> [UInt16] {
        guard preferredPort != 0 else { return [0] }
        var ports: [UInt16] = []
        ports.reserveCapacity(portSearchCount)
        for offset in 0..<portSearchCount {
            let candidate = Int(preferredPort) + offset
            guard candidate <= Int(UInt16.max) else { break }
            ports.append(UInt16(candidate))
        }
        return ports.isEmpty ? [preferredPort] : ports
    }

    private func makeListener(preferredPort port: UInt16) throws -> (Int32, UInt16) {
        #if canImport(Darwin)
        let streamType = SOCK_STREAM
        #else
        let streamType = Int32(SOCK_STREAM.rawValue)
        #endif
        let descriptor = socket(AF_INET, streamType, 0)
        guard descriptor >= 0 else {
            throw DebugBridgeServerError.allPortsUnavailable(
                preferredPort: preferredPort,
                lastErrno: errno
            )
        }

        var reuseAddress: Int32 = 1
        _ = withUnsafePointer(to: &reuseAddress) {
            setsockopt(
                descriptor,
                SOL_SOCKET,
                SO_REUSEADDR,
                $0,
                socklen_t(MemoryLayout<Int32>.size)
            )
        }

        var address = loopbackAddress(port: port)
        let bindResult = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(
                    descriptor,
                    $0,
                    socklen_t(MemoryLayout<sockaddr_in>.size)
                )
            }
        }
        guard bindResult == 0 else {
            let code = errno
            close(descriptor)
            throw DebugBridgeServerError.allPortsUnavailable(
                preferredPort: preferredPort,
                lastErrno: code
            )
        }

        guard listen(descriptor, 16) == 0 else {
            let code = errno
            close(descriptor)
            throw DebugBridgeServerError.allPortsUnavailable(
                preferredPort: preferredPort,
                lastErrno: code
            )
        }

        var boundAddress = sockaddr_in()
        var boundLength = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameResult = withUnsafeMutablePointer(to: &boundAddress) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(descriptor, $0, &boundLength)
            }
        }
        guard nameResult == 0 else {
            let code = errno
            close(descriptor)
            throw DebugBridgeServerError.allPortsUnavailable(
                preferredPort: preferredPort,
                lastErrno: code
            )
        }
        let actualPort = UInt16(bigEndian: boundAddress.sin_port)
        return (descriptor, actualPort)
    }

    private func loopbackAddress(port: UInt16) -> sockaddr_in {
        var address = sockaddr_in()
        #if canImport(Darwin)
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        #endif
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        _ = "127.0.0.1".withCString { inet_pton(AF_INET, $0, &address.sin_addr) }
        return address
    }

    private static func acceptLoop(
        weakReference: WeakServerReference,
        listener: Int32,
        generation: UInt64
    ) async {
        defer { close(listener) }
        while let server = weakReference.value {
            guard server.isCurrent(generation: generation) else { return }
            let outcome = server.pollAndAccept(
                listener: listener,
                generation: generation
            )
            switch outcome {
            case .stop:
                return
            case .accepted:
                await Task.yield()
            case .idle:
                do {
                    try await Task.sleep(nanoseconds: 20_000_000)
                } catch {
                    return
                }
            }
        }
    }

    private enum AcceptOutcome {
        case stop
        case accepted
        case idle
    }

    private func pollAndAccept(
        listener: Int32,
        generation: UInt64
    ) -> AcceptOutcome {
        var descriptor = pollfd(
            fd: listener,
            events: Int16(POLLIN),
            revents: 0
        )
        let pollResult = poll(&descriptor, 1, 0)
        if pollResult < 0 {
            return errno == EINTR ? .idle : .stop
        }
        guard pollResult > 0 else { return .idle }
        guard (descriptor.revents & Int16(POLLIN)) != 0 else { return .idle }

        let client = accept(listener, nil, nil)
        guard client >= 0 else {
            if errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK {
                return .idle
            }
            return .stop
        }
        guard reserveConnection(client, generation: generation) else {
            close(client)
            return .idle
        }
        Task.detached(priority: .utility) { [weak self] in
            guard let self else {
                close(client)
                return
            }
            await self.handleConnection(descriptor: client, generation: generation)
        }
        return .accepted
    }

    private func reserveConnection(_ descriptor: Int32, generation: UInt64) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard state.running,
              state.generation == generation,
              state.activeConnections.count < maximumConnections else {
            return false
        }
        state.activeConnections[descriptor] = generation
        return true
    }

    private func finishConnection(_ descriptor: Int32) {
        lock.lock()
        state.activeConnections.removeValue(forKey: descriptor)
        lock.unlock()
        _ = shutdown(descriptor, Int32(SHUT_RDWR))
        close(descriptor)
    }

    private func isCurrent(generation: UInt64) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return state.running && state.generation == generation
    }

    private func handleConnection(descriptor: Int32, generation: UInt64) async {
        defer { finishConnection(descriptor) }
        configureClientSocket(descriptor)

        let request: Request
        do {
            request = try readRequest(descriptor: descriptor)
        } catch let failure as ReadFailure {
            let response = response(for: failure)
            try? writeResponse(response, descriptor: descriptor)
            return
        } catch {
            try? writeResponse(
                DebugBridgeHTTPResponse.json(
                    ["error": "bad_request"],
                    statusCode: 400
                ),
                descriptor: descriptor
            )
            return
        }

        switch await route(request, generation: generation) {
        case let .response(response):
            try? writeResponse(response, descriptor: descriptor)
        case let .eventStream(sinceVersion):
            await streamEvents(
                descriptor: descriptor,
                sinceVersion: sinceVersion,
                generation: generation
            )
        }
    }

    private func configureClientSocket(_ descriptor: Int32) {
        var timeout = timeval()
        timeout.tv_sec = requestTimeoutSeconds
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
    }

    private func response(for failure: ReadFailure) -> DebugBridgeHTTPResponse {
        switch failure {
        case .connectionClosed:
            return .json(["error": "connection_closed"], statusCode: 400)
        case .timedOut:
            return .json(["error": "request_timeout"], statusCode: 408)
        case let .malformed(message):
            return .json(["error": "bad_request", "detail": message], statusCode: 400)
        case .headersTooLarge:
            return .json(["error": "headers_too_large"], statusCode: 431)
        case .bodyTooLarge:
            return .json(["error": "body_too_large"], statusCode: 413)
        }
    }

    private func readRequest(descriptor: Int32) throws -> Request {
        var buffer = Data()
        var headerStart: Int?
        while headerStart == nil {
            if buffer.count > maximumHeaderBytes {
                throw ReadFailure.headersTooLarge
            }
            let chunk = try receive(descriptor: descriptor, maximumCount: 4_096)
            if chunk.isEmpty {
                throw buffer.isEmpty ? ReadFailure.connectionClosed : ReadFailure.malformed("incomplete_headers")
            }
            buffer.append(chunk)
            headerStart = headerSeparatorStart(in: buffer)
        }

        guard let separatorStart = headerStart,
              separatorStart <= maximumHeaderBytes else {
            throw ReadFailure.headersTooLarge
        }
        let headerData = Data(buffer.prefix(separatorStart))
        guard let headerText = String(data: headerData, encoding: .utf8) else {
            throw ReadFailure.malformed("headers_not_utf8")
        }
        let lines = headerText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first, !requestLine.isEmpty else {
            throw ReadFailure.malformed("missing_request_line")
        }
        let parts = requestLine.split(
            separator: " ",
            maxSplits: 2,
            omittingEmptySubsequences: true
        )
        guard parts.count == 3 else {
            throw ReadFailure.malformed("invalid_request_line")
        }
        let method = parts[0].uppercased()
        let target = String(parts[1])
        let version = String(parts[2])
        guard version == "HTTP/1.1" || version == "HTTP/1.0" else {
            throw ReadFailure.malformed("unsupported_http_version")
        }
        let normalizedTarget: String
        if target.hasPrefix("/") {
            normalizedTarget = target
        } else if let components = URLComponents(string: target),
                  let scheme = components.scheme?.lowercased(),
                  scheme == "http",
                  components.host != nil {
            let path = components.percentEncodedPath.isEmpty
                ? "/"
                : components.percentEncodedPath
            normalizedTarget = path + (components.percentEncodedQuery.map { "?\($0)" } ?? "")
        } else {
            throw ReadFailure.malformed("invalid_target")
        }

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard !line.isEmpty else { continue }
            guard let colon = line.firstIndex(of: ":") else {
                throw ReadFailure.malformed("invalid_header")
            }
            let name = line[..<colon]
                .trimmingCharacters(in: .whitespaces)
                .lowercased()
            let value = line[line.index(after: colon)...]
                .trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else {
                throw ReadFailure.malformed("empty_header_name")
            }
            headers[name] = value
        }

        if let transferEncoding = headers["transfer-encoding"],
           !transferEncoding.isEmpty {
            throw ReadFailure.malformed("chunked_body_not_supported")
        }
        let contentLength: Int
        if let rawLength = headers["content-length"] {
            guard let parsed = Int(rawLength), parsed >= 0 else {
                throw ReadFailure.malformed("invalid_content_length")
            }
            contentLength = parsed
        } else {
            contentLength = 0
        }
        guard contentLength <= maximumBodyBytes else {
            throw ReadFailure.bodyTooLarge
        }

        let consumed = separatorStart + 4
        while buffer.count - consumed < contentLength {
            let needed = contentLength - (buffer.count - consumed)
            let chunk = try receive(
                descriptor: descriptor,
                maximumCount: min(max(needed, 1), 4_096)
            )
            if chunk.isEmpty {
                throw ReadFailure.malformed("incomplete_body")
            }
            buffer.append(chunk)
        }
        let body = Data(buffer.dropFirst(consumed).prefix(contentLength))
        let (path, query) = parseTarget(normalizedTarget)
        return Request(
            method: method,
            path: normalizePath(path),
            query: query,
            headers: headers,
            body: body
        )
    }

    private func headerSeparatorStart(in data: Data) -> Int? {
        let bytes = [UInt8](data)
        guard bytes.count >= 4 else { return nil }
        for index in 0...(bytes.count - 4)
        where bytes[index] == 13
            && bytes[index + 1] == 10
            && bytes[index + 2] == 13
            && bytes[index + 3] == 10 {
            return index
        }
        return nil
    }

    private func receive(descriptor: Int32, maximumCount: Int) throws -> Data {
        var buffer = [UInt8](repeating: 0, count: maximumCount)
        while true {
            let count = buffer.withUnsafeMutableBytes {
                recv(descriptor, $0.baseAddress, $0.count, 0)
            }
            if count > 0 {
                return Data(buffer.prefix(count))
            }
            if count == 0 {
                return Data()
            }
            if errno == EINTR { continue }
            if errno == EAGAIN || errno == EWOULDBLOCK {
                throw ReadFailure.timedOut
            }
            throw ReadFailure.connectionClosed
        }
    }

    private func parseTarget(_ target: String) -> (String, [String: String]) {
        let pieces = target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let path = pieces.first.map(String.init) ?? "/"
        guard pieces.count == 2 else { return (path, [:]) }
        var query: [String: String] = [:]
        for pair in pieces[1].split(separator: "&", omittingEmptySubsequences: true) {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let key = formDecoded(String(parts.first ?? ""))
            let value = formDecoded(parts.count == 2 ? String(parts[1]) : "")
            guard !key.isEmpty else { continue }
            query[key] = value
        }
        return (path, query)
    }

    private func normalizePath(_ path: String) -> String {
        guard path.count > 1 else { return path }
        var normalized = path
        while normalized.count > 1 && normalized.hasSuffix("/") {
            normalized.removeLast()
        }
        return normalized
    }

    private func formDecoded(_ value: String) -> String {
        value
            .replacingOccurrences(of: "+", with: " ")
            .removingPercentEncoding ?? value
    }

    private func route(_ request: Request, generation: UInt64) async -> RouteResult {
        if request.method == "POST" && request.path == "/session" {
            return .response(handleSessionRequest(request))
        }
        guard request.method == "GET" else {
            return .response(DebugBridgeHTTPResponse(
                statusCode: 405,
                headers: ["Allow": "GET, POST"],
                body: Data(#"{"error":"method_not_allowed"}"#.utf8)
            ))
        }
        if request.path == "/favicon.ico" {
            return .response(DebugBridgeHTTPResponse(statusCode: 204))
        }
        if request.path == "/" {
            guard isAuthorized(request) else {
                return .response(.html(DebugBridgeAuthPage.login()))
            }
            return .response(await handlers.home())
        }
        if request.path == "/api/health" {
            return .response(await handlers.health())
        }
        guard request.path.hasPrefix("/api/") else {
            return .response(.json(["error": "not_found"], statusCode: 404))
        }
        guard isAuthorized(request) else {
            return .response(.json(["error": "unauthorized"], statusCode: 401))
        }

        switch request.path {
        case "/api/state":
            return .response(await handlers.state())
        case "/api/logs":
            let since = request.query["since"].flatMap(Int64.init)
            let includeRaw = rawQueryValue(request.query["raw"])
            return .response(await handlers.logs(since, includeRaw))
        case "/api/telemetry":
            let includeRaw = rawQueryValue(request.query["raw"])
            return .response(await handlers.telemetry(includeRaw))
        case "/api/screen.jpg":
            return .response(await handlers.screenJPEG())
        case "/api/events":
            guard handlers.event != nil else {
                return .response(DebugBridgeHTTPResponse(statusCode: 204))
            }
            let queryVersion = request.query["since"].flatMap(UInt64.init)
            let lastEventID = request.headers["last-event-id"].flatMap(UInt64.init)
            return .eventStream(sinceVersion: lastEventID ?? queryVersion ?? 0)
        default:
            return .response(.json(["error": "not_found"], statusCode: 404))
        }
    }

    private func handleSessionRequest(_ request: Request) -> DebugBridgeHTTPResponse {
        let contentType = request.headers["content-type"]?
            .split(separator: ";", maxSplits: 1)
            .first
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() } ?? ""
        let wantsJSON = contentType == "application/json"
        let suppliedToken: String

        if wantsJSON {
            struct TokenBody: Decodable {
                let token: String
            }
            guard let body = try? JSONDecoder().decode(TokenBody.self, from: request.body),
                  !body.token.isEmpty else {
                return .json(["error": "invalid_request"], statusCode: 400)
            }
            suppliedToken = body.token
        } else if contentType == "application/x-www-form-urlencoded" {
            guard let body = String(data: request.body, encoding: .utf8) else {
                return .html(DebugBridgeAuthPage.login(error: "请求格式无效。"))
            }
            var fields: [String: String] = [:]
            for pair in body.split(separator: "&", omittingEmptySubsequences: true) {
                let parts = pair.split(
                    separator: "=",
                    maxSplits: 1,
                    omittingEmptySubsequences: false
                )
                let key = formDecoded(String(parts.first ?? ""))
                let value = formDecoded(parts.count == 2 ? String(parts[1]) : "")
                fields[key] = value
            }
            suppliedToken = fields["token"] ?? ""
        } else {
            return .json(["error": "unsupported_content_type"], statusCode: 415)
        }

        let credentials = currentCredentials()
        guard !credentials.token.isEmpty,
              constantTimeEquals(suppliedToken, credentials.token) else {
            if wantsJSON {
                return .json(["error": "invalid_token"], statusCode: 401)
            }
            return DebugBridgeHTTPResponse(
                statusCode: 401,
                headers: ["Content-Type": "text/html; charset=utf-8"],
                body: Data(DebugBridgeAuthPage.login(
                    error: "令牌无效或已过期，请查看 App 当前显示的令牌。"
                ).utf8)
            )
        }

        let cookie = "DebugBridgeSession=\(credentials.sessionSecret); "
            + "HttpOnly; SameSite=Strict; Path=/; Max-Age=86400"
        if wantsJSON {
            return DebugBridgeHTTPResponse(
                headers: [
                    "Content-Type": "application/json; charset=utf-8",
                    "Set-Cookie": cookie,
                ],
                body: Data(#"{"ok":true}"#.utf8)
            )
        }
        return DebugBridgeHTTPResponse(
            statusCode: 302,
            headers: [
                "Location": "/",
                "Set-Cookie": cookie,
            ]
        )
    }

    private func currentCredentials() -> (token: String, sessionSecret: String) {
        lock.lock()
        defer { lock.unlock() }
        return (state.endpoint?.token ?? "", state.sessionSecret)
    }

    private func isAuthorized(_ request: Request) -> Bool {
        let credentials = currentCredentials()
        guard !credentials.token.isEmpty, !credentials.sessionSecret.isEmpty else {
            return false
        }
        if let authorization = request.headers["authorization"] {
            let pieces = authorization.split(maxSplits: 1, whereSeparator: { $0 == " " })
            if pieces.count == 2,
               pieces[0].caseInsensitiveCompare("Bearer") == .orderedSame,
               constantTimeEquals(String(pieces[1]), credentials.token) {
                return true
            }
        }
        if let cookieHeader = request.headers["cookie"] {
            for component in cookieHeader.split(separator: ";") {
                let pair = component.split(
                    separator: "=",
                    maxSplits: 1,
                    omittingEmptySubsequences: false
                )
                guard pair.count == 2 else { continue }
                let name = pair[0].trimmingCharacters(in: .whitespaces)
                guard name == "DebugBridgeSession" else { continue }
                let value = pair[1].trimmingCharacters(in: .whitespaces)
                if constantTimeEquals(value, credentials.sessionSecret) {
                    return true
                }
            }
        }
        return false
    }

    private func rawQueryValue(_ value: String?) -> Bool {
        guard let value else { return false }
        switch value.lowercased() {
        case "1", "true", "yes", "on":
            return true
        default:
            return false
        }
    }

    private func streamEvents(
        descriptor: Int32,
        sinceVersion: UInt64,
        generation: UInt64
    ) async {
        guard let eventHandler = handlers.event else { return }
        let header = [
            "HTTP/1.1 200 OK",
            "Content-Type: text/event-stream; charset=utf-8",
            "Cache-Control: no-cache, no-store",
            "Connection: keep-alive",
            "X-Accel-Buffering: no",
            "X-Content-Type-Options: nosniff",
            "Referrer-Policy: no-referrer",
            "",
            "",
        ].joined(separator: "\r\n")
        guard (try? writeAll(Data(header.utf8), descriptor: descriptor)) != nil else {
            return
        }

        let startedAt = Date()
        var lastHeartbeat = Date()
        var currentVersion = sinceVersion
        var hasSentInitialEvent = false

        while isCurrent(generation: generation) && !Task.isCancelled {
            if let event = await eventHandler(currentVersion),
               !hasSentInitialEvent || event.version != currentVersion {
                let block = eventPayload(event)
                guard (try? writeAll(Data(block.utf8), descriptor: descriptor)) != nil else {
                    return
                }
                currentVersion = event.version
                hasSentInitialEvent = true
                lastHeartbeat = Date()
            } else if Date().timeIntervalSince(lastHeartbeat) >= eventHeartbeatInterval {
                guard (try? writeAll(Data(": keep-alive\n\n".utf8), descriptor: descriptor)) != nil else {
                    return
                }
                lastHeartbeat = Date()
            }

            if Date().timeIntervalSince(startedAt) >= eventStreamLifetime {
                return
            }
            do {
                try await Task.sleep(nanoseconds: eventPollNanoseconds)
            } catch {
                return
            }
        }
    }

    private func eventPayload(_ event: DebugBridgeEvent) -> String {
        let text = String(data: event.data, encoding: .utf8) ?? "{}"
        var lines: [String] = []
        lines.append("id: \(event.version)")
        lines.append("event: update")
        let dataLines = text.split(whereSeparator: \.isNewline)
        if dataLines.isEmpty {
            lines.append("data: {}")
        } else {
            for line in dataLines {
                lines.append("data: \(line)")
            }
        }
        lines.append("")
        lines.append("")
        return lines.joined(separator: "\n")
    }

    private func writeResponse(
        _ response: DebugBridgeHTTPResponse,
        descriptor: Int32
    ) throws {
        var headers = sanitizedHeaders(response.headers)
        setHeaderIfMissing("Content-Type", value: "application/octet-stream", in: &headers)
        setHeaderIfMissing("Cache-Control", value: "no-store", in: &headers)
        setHeaderIfMissing("X-Content-Type-Options", value: "nosniff", in: &headers)
        setHeaderIfMissing("Referrer-Policy", value: "no-referrer", in: &headers)
        setHeaderIfMissing("Connection", value: "close", in: &headers)
        headers["Content-Length"] = "\(response.body.count)"

        let contentType = headerValue("Content-Type", in: headers)?.lowercased() ?? ""
        if contentType.contains("text/html") {
            setHeaderIfMissing(
                "Content-Security-Policy",
                value: "default-src 'none'; style-src 'unsafe-inline'; "
                    + "script-src 'unsafe-inline'; img-src 'self' data:; "
                    + "connect-src 'self'; base-uri 'none'; form-action 'self'; "
                    + "frame-ancestors 'none'",
                in: &headers
            )
        }

        var head = "HTTP/1.1 \(response.statusCode) \(reasonPhrase(response.statusCode))\r\n"
        for (name, value) in headers.sorted(by: { $0.key < $1.key }) {
            head += "\(name): \(value)\r\n"
        }
        head += "\r\n"
        var payload = Data(head.utf8)
        payload.append(response.body)
        try writeAll(payload, descriptor: descriptor)
    }

    private func sanitizedHeaders(_ source: [String: String]) -> [String: String] {
        var result: [String: String] = [:]
        for (rawName, rawValue) in source {
            let name = rawName
                .replacingOccurrences(of: "\r", with: "")
                .replacingOccurrences(of: "\n", with: "")
                .trimmingCharacters(in: .whitespaces)
            let value = rawValue
                .replacingOccurrences(of: "\r", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
            guard !name.isEmpty else { continue }
            result[name] = value
        }
        return result
    }

    private func setHeaderIfMissing(
        _ name: String,
        value: String,
        in headers: inout [String: String]
    ) {
        guard headerValue(name, in: headers) == nil else { return }
        headers[name] = value
    }

    private func headerValue(
        _ name: String,
        in headers: [String: String]
    ) -> String? {
        headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
    }

    private func writeAll(_ data: Data, descriptor: Int32) throws {
        guard !data.isEmpty else { return }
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
                    throw ReadFailure.timedOut
                }
                throw ReadFailure.connectionClosed
            }
        }
    }

    private func reasonPhrase(_ statusCode: Int) -> String {
        switch statusCode {
        case 200: return "OK"
        case 204: return "No Content"
        case 302: return "Found"
        case 400: return "Bad Request"
        case 401: return "Unauthorized"
        case 403: return "Forbidden"
        case 404: return "Not Found"
        case 405: return "Method Not Allowed"
        case 408: return "Request Timeout"
        case 413: return "Payload Too Large"
        case 415: return "Unsupported Media Type"
        case 431: return "Request Header Fields Too Large"
        case 500: return "Internal Server Error"
        case 503: return "Service Unavailable"
        default: return "OK"
        }
    }

    private func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
        let left = Array(lhs.utf8)
        let right = Array(rhs.utf8)
        var difference = left.count ^ right.count
        let count = max(left.count, right.count)
        for index in 0..<count {
            let leftByte = index < left.count ? left[index] : 0
            let rightByte = index < right.count ? right[index] : 0
            difference |= Int(leftByte ^ rightByte)
        }
        return difference == 0
    }

    private static func randomHex(byteCount: Int) -> String {
        var generator = SystemRandomNumberGenerator()
        var bytes = [UInt8]()
        bytes.reserveCapacity(byteCount)
        for _ in 0..<byteCount {
            bytes.append(UInt8.random(in: UInt8.min...UInt8.max, using: &generator))
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    private static func isValidHexToken(_ token: String) -> Bool {
        let bytes = Array(token.utf8)
        guard bytes.count == 64 else { return false }
        return bytes.allSatisfy { byte in
            (byte >= 48 && byte <= 57)
                || (byte >= 65 && byte <= 70)
                || (byte >= 97 && byte <= 102)
        }
    }
}
#endif
