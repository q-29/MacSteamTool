import Foundation
import Darwin
import CryptoKit

/// A deliberately small Streamable HTTP MCP endpoint bound to loopback.
/// Every request requires a bearer token; browser cross-origin requests are
/// rejected with Host and Origin checks. The server has no remote access.
public final class MCPServer: @unchecked Sendable {
    public let requestedPort: Int
    public private(set) var boundPort: UInt16 = 0
    public let context: MCPTools.Context

    private let token: String
    private let lock = NSLock()
    private let toolLock = NSLock()
    private var listenFD: Int32 = -1
    private var source: DispatchSourceRead?
    private let acceptQueue = DispatchQueue(label: "MacSteamTool.MCP.accept")
    private let clientQueue = DispatchQueue(label: "MacSteamTool.MCP.client", attributes: .concurrent)

    public init(context: MCPTools.Context, port: Int, token: String) {
        self.context = context
        self.requestedPort = port
        self.token = token
    }

    @discardableResult
    public func start() throws -> UInt16 {
        guard MCPTokenStore.valid(token) else { throw AppFailure("MCP token is invalid; regenerate it in Settings") }
        guard (0...65535).contains(requestedPort) else { throw AppFailure("MCP port must be between 1024 and 65535") }
        lock.lock()
        let alreadyRunning = source != nil
        lock.unlock()
        guard !alreadyRunning else { throw AppFailure("MCP server is already running") }

        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw AppFailure("MCP could not create a socket: \(errnoText())") }
        var reuse: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))

        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.stride)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(requestedPort).bigEndian
        guard inet_pton(AF_INET, "127.0.0.1", &address.sin_addr) == 1 else {
            close(fd); throw AppFailure("MCP could not prepare the loopback address")
        }
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.stride))
            }
        }
        guard bound == 0 else {
            let message = errnoText()
            close(fd)
            throw AppFailure("MCP could not bind 127.0.0.1:\(requestedPort): \(message)")
        }
        guard listen(fd, 16) == 0 else {
            let message = errnoText()
            close(fd)
            throw AppFailure("MCP could not listen: \(message)")
        }
        var actual = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.stride)
        let named = withUnsafeMutablePointer(to: &actual) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(fd, $0, &length)
            }
        }
        guard named == 0 else {
            let message = errnoText()
            close(fd)
            throw AppFailure("MCP could not read its bound port: \(message)")
        }
        boundPort = UInt16(bigEndian: actual.sin_port)
        guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else {
            let message = errnoText()
            close(fd)
            throw AppFailure("MCP could not configure the listener: \(message)")
        }

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: acceptQueue)
        source.setEventHandler { [weak self] in self?.acceptAvailable() }
        lock.lock()
        listenFD = fd
        self.source = source
        lock.unlock()
        source.resume()
        return boundPort
    }

    public func stop() {
        lock.lock()
        let source = self.source
        let fd = listenFD
        self.source = nil
        listenFD = -1
        lock.unlock()
        source?.cancel()
        if fd >= 0 { close(fd) }
    }

    deinit { stop() }

    private func acceptAvailable() {
        lock.lock()
        let listener = listenFD
        lock.unlock()
        guard listener >= 0 else { return }
        while true {
            let client = accept(listener, nil, nil)
            if client < 0 {
                if errno == EINTR { continue }
                if errno == EAGAIN || errno == EWOULDBLOCK { return }
                return
            }
            // accept() can inherit O_NONBLOCK from the listener; make the client
            // blocking so SO_RCVTIMEO governs reads instead of instant EAGAIN.
            let flags = fcntl(client, F_GETFL)
            if flags >= 0 { _ = fcntl(client, F_SETFL, flags & ~O_NONBLOCK) }
            var timeout = timeval(tv_sec: 5, tv_usec: 0)
            setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            var noSignal: Int32 = 1
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
            clientQueue.async { [weak self] in
                guard let self else { close(client); return }
                self.handle(client)
            }
        }
    }

    private struct Request {
        var method: String
        var target: String
        var headers: [String: String]
        var body: Data
    }

    private struct Response {
        var status: Int
        var headers: [String: String] = [:]
        var body: Data? = nil
    }

    private func handle(_ fd: Int32) {
        defer { shutdown(fd, SHUT_RDWR); close(fd) }
        let request: Request
        do {
            request = try readRequest(fd)
        } catch let failure as HTTPFailure {
            send(fd, Response(status: failure.status, body: jsonBody(["error": failure.message])))
            return
        } catch {
            send(fd, Response(status: 400, body: jsonBody(["error": "Malformed HTTP request"])))
            return
        }

        let host = request.headers["host"]?.lowercased() ?? ""
        let allowedHosts = ["127.0.0.1:\(boundPort)", "localhost:\(boundPort)"]
        guard allowedHosts.contains(host) else {
            send(fd, Response(status: 403, body: jsonBody(["error": "Invalid Host header"])))
            return
        }
        if let origin = request.headers["origin"]?.lowercased(),
           !allowedHosts.map({ "http://\($0)" }).contains(origin) {
            send(fd, Response(status: 403, body: jsonBody(["error": "Origin is not allowed"])))
            return
        }
        guard let authorization = request.headers["authorization"],
              validAuthorization(authorization) else {
            send(fd, Response(status: 401, headers: ["WWW-Authenticate": "Bearer realm=\"MacSteamTool MCP\""],
                               body: jsonBody(["error": "Unauthorized"])))
            return
        }

        guard request.target.split(separator: "?").first == "/mcp" else {
            send(fd, Response(status: 404, body: jsonBody(["error": "Not found"])))
            return
        }
        switch request.method {
        case "GET", "DELETE", "OPTIONS", "HEAD":
            send(fd, Response(status: 405, headers: ["Allow": "POST"], body: jsonBody(["error": "Use POST for MCP requests"])))
        case "POST":
            if let version = request.headers["mcp-protocol-version"], !MCPProtocol.versionAllowed(version) {
                send(fd, Response(status: 400, body: jsonBody(["error": "Unsupported MCP protocol version"])))
                return
            }
            if let type = request.headers["content-type"]?.lowercased(), !type.contains("application/json") {
                send(fd, Response(status: 415, body: jsonBody(["error": "Content-Type must be application/json"])))
                return
            }
            let result = execute(request.body)
            send(fd, Response(status: result.status,
                              headers: ["MCP-Protocol-Version": MCPProtocol.latestVersion],
                              body: result.body))
        default:
            send(fd, Response(status: 405, headers: ["Allow": "POST"], body: jsonBody(["error": "Method not allowed"])))
        }
    }

    private func execute(_ body: Data) -> MCPHTTPResult {
        // Concurrent HTTP connections must not race on configuration writes
        // or scan while a tool is mutating library files.
        toolLock.lock()
        defer { toolLock.unlock() }
        return MCPProtocol.handle(body, context: context)
    }

    private func validAuthorization(_ header: String) -> Bool {
        let parts = header.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        guard parts.count == 2, parts[0].lowercased() == "bearer" else { return false }
        let supplied = Data(parts[1].trimmingCharacters(in: .whitespaces).utf8)
        let expected = Data(token.utf8)
        let a = SHA256.hash(data: supplied), b = SHA256.hash(data: expected)
        var difference: UInt8 = 0
        for (x, y) in zip(a, b) { difference |= x ^ y }
        return difference == 0
    }

    private struct HTTPFailure: Error {
        var status: Int
        var message: String
    }

    private func readRequest(_ fd: Int32) throws -> Request {
        var buffer = Data()
        var headerEnd: Range<Data.Index>?
        while headerEnd == nil {
            if buffer.count > 16 * 1024 { throw HTTPFailure(status: 431, message: "Request headers are too large") }
            let chunk = try receive(fd, limit: 4096)
            if chunk.isEmpty { throw HTTPFailure(status: 400, message: "Incomplete request") }
            buffer.append(chunk)
            headerEnd = buffer.range(of: Data("\r\n\r\n".utf8))
        }
        guard let headerEnd else { throw HTTPFailure(status: 400, message: "Incomplete request headers") }
        let headerData = Data(buffer[..<headerEnd.lowerBound])
        guard let headerText = String(data: headerData, encoding: .utf8) else {
            throw HTTPFailure(status: 400, message: "Headers must be UTF-8")
        }
        let lines = headerText.components(separatedBy: "\r\n")
        let requestLine = lines.first?.split(separator: " ", omittingEmptySubsequences: true) ?? []
        guard requestLine.count == 3, requestLine[2].hasPrefix("HTTP/1.") else {
            throw HTTPFailure(status: 400, message: "Malformed request line")
        }
        let method = String(requestLine[0]).uppercased()
        let target = String(requestLine[1])
        guard target.hasPrefix("/") else { throw HTTPFailure(status: 400, message: "Invalid request target") }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else {
                throw HTTPFailure(status: 400, message: "Malformed header")
            }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, name.utf8.allSatisfy({ $0 > 32 && $0 < 127 }) else {
                throw HTTPFailure(status: 400, message: "Malformed header name")
            }
            if name == "content-length", headers[name] != nil {
                throw HTTPFailure(status: 400, message: "Duplicate Content-Length")
            }
            if name == "transfer-encoding" {
                throw HTTPFailure(status: 501, message: "Chunked requests are not supported")
            }
            headers[name] = value
        }
        var length = 0
        if let text = headers["content-length"] {
            guard let parsed = Int(text), parsed >= 0 else {
                throw HTTPFailure(status: 400, message: "Invalid Content-Length")
            }
            length = parsed
        }
        guard length <= 1024 * 1024 else {
            throw HTTPFailure(status: 413, message: "Request body is too large")
        }
        var body = Data(buffer[headerEnd.upperBound...])
        while body.count < length {
            let chunk = try receive(fd, limit: min(4096, length - body.count))
            if chunk.isEmpty { throw HTTPFailure(status: 400, message: "Incomplete request body") }
            body.append(chunk)
        }
        if body.count > length { body = body.prefix(length) }
        return Request(method: method, target: target, headers: headers, body: body)
    }

    private func receive(_ fd: Int32, limit: Int) throws -> Data {
        var bytes = [UInt8](repeating: 0, count: limit)
        while true {
            let count = recv(fd, &bytes, limit, 0)
            if count > 0 { return Data(bytes.prefix(count)) }
            if count == 0 { return Data() }
            if errno == EINTR { continue }
            if errno == EAGAIN || errno == EWOULDBLOCK { throw HTTPFailure(status: 408, message: "Request timed out") }
            throw HTTPFailure(status: 400, message: "Connection read failed")
        }
    }

    private func send(_ fd: Int32, _ response: Response) {
        let body = response.body ?? Data()
        var headers = response.headers
        if !body.isEmpty { headers["Content-Type"] = "application/json; charset=utf-8" }
        headers["Content-Length"] = String(body.count)
        headers["Cache-Control"] = "no-store"
        headers["Connection"] = "close"
        headers["X-Content-Type-Options"] = "nosniff"
        var head = "HTTP/1.1 \(response.status) \(reason(response.status))\r\n"
        for (name, value) in headers.sorted(by: { $0.key < $1.key }) {
            guard !name.contains("\r"), !name.contains("\n"), !value.contains("\r"), !value.contains("\n") else { continue }
            head += "\(name): \(value)\r\n"
        }
        head += "\r\n"
        var data = Data(head.utf8)
        data.append(body)
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var sent = 0
            while sent < raw.count {
                let count = Darwin.send(fd, base.advanced(by: sent), raw.count - sent, 0)
                if count > 0 { sent += count; continue }
                if count < 0 && errno == EINTR { continue }
                return
            }
        }
    }

    private func jsonBody(_ object: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
    }

    private func reason(_ status: Int) -> String {
        switch status {
        case 200: return "OK"
        case 202: return "Accepted"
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
        case 501: return "Not Implemented"
        default: return "Response"
        }
    }

    private func errnoText() -> String {
        String(cString: strerror(errno))
    }
}
