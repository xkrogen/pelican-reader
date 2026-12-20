import Foundation
import Network

@MainActor
final class OfflineLoopbackServer {
    private static let host = "127.0.0.1"
    private static let connectionLimit = 64

    private let queue = DispatchQueue(label: "PelicanReader.OfflineLoopbackServer")
    private var listener: NWListener?
    private var readiness: CheckedContinuation<NWEndpoint.Port, Error>?
    private var requests: [ObjectIdentifier: OfflineHTTPRequest] = [:]

    func start(_ bundle: OfflinePageBundle) async throws -> URL {
        stop()
        try Task.checkCancellation()
        guard bundle.resources[bundle.entryPath] != nil,
              OfflineHTTPRequest.isRequestTarget(bundle.entryPath) else {
            throw URLError(.badURL)
        }

        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let listener = try NWListener(using: parameters)
        self.listener = listener
        let port = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                readiness = continuation
                listener.stateUpdateHandler = { [weak self, weak listener] state in
                    Task { @MainActor in
                        guard let self, let listener, self.listener === listener else { return }
                        switch state {
                        case .ready:
                            if let port = listener.port {
                                self.readiness?.resume(returning: port)
                                self.readiness = nil
                            } else {
                                self.stop(throwing: URLError(.cannotConnectToHost))
                            }
                        case .failed(let error), .waiting(let error):
                            self.stop(throwing: error)
                        case .cancelled:
                            self.stop()
                        default:
                            break
                        }
                    }
                }
                listener.newConnectionHandler = { [weak self, weak listener] connection in
                    Task { @MainActor in
                        guard let self, let listener, self.listener === listener,
                              let port = listener.port, self.requests.count < Self.connectionLimit else {
                            connection.cancel()
                            return
                        }
                        self.serve(connection, bundle: bundle, authority: "\(Self.host):\(port.rawValue)")
                    }
                }
                listener.start(queue: queue)
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self, self.listener === listener else { return }
                self.stop()
            }
        }

        guard self.listener === listener else { throw CancellationError() }
        do {
            try Task.checkCancellation()
            guard let url = URL(string: "http://\(Self.host):\(port.rawValue)\(bundle.entryPath)",
                                encodingInvalidCharacters: false) else {
                throw URLError(.badURL)
            }
            return url
        } catch {
            stop(throwing: error)
            throw error
        }
    }

    func stop() {
        stop(throwing: CancellationError())
    }

    deinit {
        listener?.cancel()
    }

    private func stop(throwing error: Error) {
        listener?.cancel()
        listener = nil
        readiness?.resume(throwing: error)
        readiness = nil
        let activeRequests = Array(requests.values)
        requests.removeAll()
        for request in activeRequests { request.close() }
    }

    private func serve(_ connection: NWConnection, bundle: OfflinePageBundle, authority: String) {
        let id = ObjectIdentifier(connection)
        let request = OfflineHTTPRequest(connection: connection, authority: authority, resources: bundle.resources) { [weak self] in
            self?.requests.removeValue(forKey: id)
        }
        requests[id] = request
        request.start(queue: queue)
    }
}

@MainActor
private final class OfflineHTTPRequest {
    private static let headerLimit = 16 * 1024
    private static let headerEnd = Data([13, 10, 13, 10])

    // The same policy applies to worker responses, where the document's policy
    // no longer governs new requests from the worker.
    private static let contentPolicy = [
        "default-src 'none'",
        "script-src 'self' 'unsafe-inline'",
        "style-src 'self' 'unsafe-inline'",
        "img-src 'self' data: blob:",
        "font-src 'self' data:",
        "media-src 'self' data: blob:",
        "worker-src 'self'",
        "connect-src 'none'",
        "frame-src 'none'",
        "frame-ancestors 'none'",
        "object-src 'none'",
        "form-action 'none'",
        "base-uri 'none'"
    ].joined(separator: "; ")

    private let connection: NWConnection
    private let authority: String
    private let resources: [String: OfflinePageResource]
    private let onClose: () -> Void
    private var headers = Data()
    private var timeout: Task<Void, Never>?
    private var closed = false

    init(connection: NWConnection, authority: String, resources: [String: OfflinePageResource], onClose: @escaping () -> Void) {
        self.connection = connection
        self.authority = authority
        self.resources = resources
        self.onClose = onClose
    }

    deinit {
        timeout?.cancel()
        connection.cancel()
    }

    func start(queue: DispatchQueue) {
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            guard !Task.isCancelled else { return }
            self?.close()
        }
        connection.start(queue: queue)
        receiveHeaders()
    }

    func close() {
        guard !closed else { return }
        closed = true
        timeout?.cancel()
        connection.cancel()
        onClose()
    }

    static func isRequestTarget(_ value: String) -> Bool {
        value.hasPrefix("/") && !value.contains("#")
            && value.utf8.allSatisfy { (33...126).contains($0) }
    }

    private func receiveHeaders() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: Self.headerLimit - headers.count) { [weak self] data, _, complete, error in
            Task { @MainActor in
                guard let self, !self.closed else { return }
                if let data { self.headers.append(data) }
                if let end = self.headers.range(of: Self.headerEnd) {
                    self.respond(to: self.headers[..<end.lowerBound])
                } else if self.headers.count >= Self.headerLimit {
                    self.send("431 Request Header Fields Too Large")
                } else if complete || error != nil {
                    self.close()
                } else {
                    self.receiveHeaders()
                }
            }
        }
    }

    private func respond(to headerBytes: Data) {
        guard let text = String(data: headerBytes, encoding: .ascii) else {
            send("400 Bad Request")
            return
        }
        let lines = text.components(separatedBy: "\r\n")
        let requestLine = lines[0].split(separator: " ", omittingEmptySubsequences: false)
        guard requestLine.count == 3, ["HTTP/1.0", "HTTP/1.1"].contains(requestLine[2]),
              Self.isRequestTarget(String(requestLine[1])),
              let fields = Self.readFields(lines.dropFirst()), fields["host"] == [authority],
              fields["transfer-encoding"] == nil,
              fields["content-length"] == nil || fields["content-length"] == ["0"] else {
            send("400 Bad Request")
            return
        }
        let method = requestLine[0]
        guard method == "GET" || method == "HEAD" else {
            send("405 Method Not Allowed", additionalFields: ["Allow: GET, HEAD"])
            return
        }
        // Dedicated workers fetch ordinary scripts. Service workers could
        // intercept subsequent requests and substitute the saved responses.
        guard fields["service-worker"] == nil else {
            send("403 Forbidden")
            return
        }
        guard let resource = resources[String(requestLine[1])] else {
            send("404 Not Found")
            return
        }
        send("200 OK", resource: resource, headOnly: method == "HEAD")
    }

    private static func readFields(_ lines: ArraySlice<String>) -> [String: [String]]? {
        var fields: [String: [String]] = [:]
        for line in lines {
            let parts = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, !parts[0].isEmpty, parts[0].utf8.allSatisfy(isFieldNameByte),
                  parts[1].utf8.allSatisfy({ $0 == 9 || (32...126).contains($0) }) else { return nil }
            fields[parts[0].lowercased(), default: []].append(parts[1].trimmingCharacters(in: .whitespaces))
        }
        return fields
    }

    private static func isFieldNameByte(_ byte: UInt8) -> Bool {
        (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
            || "!#$%&'*+-.^`_|~".utf8.contains(byte)
    }

    private func send(_ status: String, resource: OfflinePageResource? = nil, headOnly: Bool = false, additionalFields: [String] = []) {
        var fields = [
            "HTTP/1.1 \(status)",
            "Connection: close",
            "Cache-Control: no-store",
            "Content-Length: \(resource?.data.count ?? 0)",
            "Content-Security-Policy: \(Self.contentPolicy)",
            "Cross-Origin-Resource-Policy: same-origin",
            "Referrer-Policy: no-referrer",
            "Permissions-Policy: camera=(), microphone=(), geolocation=(), payment=(), display-capture=()",
            "X-Content-Type-Options: nosniff",
            "X-DNS-Prefetch-Control: off",
            "X-Frame-Options: DENY"
        ]
        if let resource {
            let mimeType = resource.mimeType
            let safeMIMEType = !mimeType.isEmpty && mimeType.utf8.allSatisfy { (32...126).contains($0) }
            fields.append("Content-Type: \(safeMIMEType ? mimeType : "application/octet-stream")")
        }
        fields.append(contentsOf: additionalFields)
        let header = Data((fields.joined(separator: "\r\n") + "\r\n\r\n").utf8)

        let completion: NWConnection.SendCompletion = .contentProcessed { [weak self] _ in
            Task { @MainActor in self?.close() }
        }
        guard let body = resource?.data, !body.isEmpty, !headOnly else {
            connection.send(content: header, contentContext: .finalMessage, completion: completion)
            return
        }
        connection.batch {
            connection.send(content: header, completion: .idempotent)
            connection.send(content: body, contentContext: .finalMessage, completion: completion)
        }
    }
}
