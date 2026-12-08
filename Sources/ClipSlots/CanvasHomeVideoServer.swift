import Foundation
import Network
import UniformTypeIdentifiers

/// WebKit's media pipeline needs HTTP byte ranges. Serve only opaque tickets on
/// a random loopback port, streaming the original file without copying it.
final class CanvasHomeVideoServer {
    private let queue = DispatchQueue(label: "com.clipslots.home.video", qos: .utility)
    private var listener: NWListener?
    private var files: [String: URL] = [:]
    private var requests: [ObjectIdentifier: Request] = [:]
    private var stopped = false
    var onReady: ((URL?) -> Void)?

    func start() {
        queue.async { [self] in
            guard !stopped, listener == nil else { return }
            do {
                let parameters = NWParameters.tcp
                parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
                let listener = try NWListener(using: parameters)
                self.listener = listener
                listener.stateUpdateHandler = { [weak self, weak listener] state in
                    guard let self else { return }
                    switch state {
                    case .ready:
                        let url = listener?.port.flatMap { URL(string: "http://127.0.0.1:\($0.rawValue)") }
                        DispatchQueue.main.async { [weak self] in self?.onReady?(url) }
                    case .failed:
                        DispatchQueue.main.async { [weak self] in self?.onReady?(nil) }
                    default: break
                    }
                }
                listener.newConnectionHandler = { [weak self] connection in
                    guard let self, !self.stopped, self.requests.count < 8 else { connection.cancel(); return }
                    let request = Request(connection: connection, files: { [weak self] in self?.files ?? [:] })
                    let key = ObjectIdentifier(request)
                    self.requests[key] = request
                    request.onFinish = { [weak self] in self?.requests.removeValue(forKey: key) }
                    request.start(queue: self.queue)
                }
                listener.start(queue: queue)
            } catch {
                DispatchQueue.main.async { [weak self] in self?.onReady?(nil) }
            }
        }
    }

    func replace(_ files: [String: URL]) {
        queue.async { [self] in
            self.files = files
            for request in Array(requests.values) {
                if let ticket = request.ticket, files[ticket] == nil { request.finish() }
            }
        }
    }

    func stop() {
        queue.async { [self] in
            stopped = true
            listener?.cancel(); listener = nil
            for request in Array(requests.values) { request.finish() }
            files = [:]
        }
    }

    /// Inclusive single-range parsing, including suffix and open-ended ranges.
    static func byteRange(_ header: String?, length: UInt64) -> ClosedRange<UInt64>? {
        guard length > 0 else { return nil }
        guard let header else { return 0...(length - 1) }
        guard header.hasPrefix("bytes=") else { return nil }
        let parts = header.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        if parts[0].isEmpty {
            guard let suffix = UInt64(parts[1]), suffix > 0 else { return nil }
            return (length - min(length, suffix))...(length - 1)
        }
        guard let start = UInt64(parts[0]), start < length else { return nil }
        let end: UInt64
        if parts[1].isEmpty { end = length - 1 }
        else {
            guard let requested = UInt64(parts[1]), requested >= start else { return nil }
            end = min(requested, length - 1)
        }
        return start...end
    }

    private final class Request {
        let connection: NWConnection
        let files: () -> [String: URL]
        var onFinish: (() -> Void)?
        var ticket: String?
        private var header = Data()
        private var handle: FileHandle?
        private var remaining: UInt64 = 0
        private var finished = false
        private var deadline: DispatchWorkItem?

        init(connection: NWConnection, files: @escaping () -> [String: URL]) {
            self.connection = connection; self.files = files
        }
        func start(queue: DispatchQueue) {
            let deadline = DispatchWorkItem { [weak self] in self?.finish() }
            self.deadline = deadline
            queue.asyncAfter(deadline: .now() + 60, execute: deadline)
            connection.stateUpdateHandler = { [weak self] state in
                if case .failed = state { self?.finish() }
                if case .cancelled = state { self?.finish() }
            }
            connection.start(queue: queue)
            receive()
        }
        func finish() {
            guard !finished else { return }
            finished = true
            deadline?.cancel(); deadline = nil
            try? handle?.close(); handle = nil
            connection.cancel()
            onFinish?(); onFinish = nil
        }
        private func receive() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, complete, error in
                guard let self, !self.finished else { return }
                if let data { self.header.append(data) }
                guard self.header.count <= 8192 else { self.respond(431); return }
                if let end = self.header.range(of: Data("\r\n\r\n".utf8)) {
                    self.serve(String(decoding: self.header[..<end.lowerBound], as: UTF8.self))
                } else if complete || error != nil { self.finish() }
                else { self.receive() }
            }
        }
        private func serve(_ text: String) {
            let lines = text.components(separatedBy: "\r\n")
            let first = (lines.first ?? "").split(separator: " ")
            guard first.count == 3, first[0] == "GET" || first[0] == "HEAD" else { respond(405); return }
            let path = first[1].split(separator: "/", omittingEmptySubsequences: true)
            guard path.count == 2, path[0] == "video", UUID(uuidString: String(path[1])) != nil,
                  let url = files()[String(path[1])] else { respond(404); return }
            ticket = String(path[1])
            let headers = lines.dropFirst().reduce(into: [String: String]()) { result, line in
                guard let colon = line.firstIndex(of: ":") else { return }
                result[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            }
            let original = url.resolvingSymlinksInPath()
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: original.path),
                  let size = (attributes[.size] as? NSNumber)?.uint64Value else { respond(404); return }
            guard let range = CanvasHomeVideoServer.byteRange(headers["range"], length: size) else {
                respond(416, extra: "Content-Range: bytes */\(size)\r\n")
                return
            }
            let count = range.upperBound - range.lowerBound + 1
            let type = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "video/mp4"
            let partial = headers["range"] != nil
            var extra = "Content-Type: \(type)\r\nAccept-Ranges: bytes\r\n"
            if partial { extra += "Content-Range: bytes \(range.lowerBound)-\(range.upperBound)/\(size)\r\n" }
            if first[0] == "HEAD" { respond(partial ? 206 : 200, length: count, extra: extra); return }
            do {
                handle = try FileHandle(forReadingFrom: original)
                try handle?.seek(toOffset: range.lowerBound)
                remaining = count
                respond(partial ? 206 : 200, length: count, extra: extra, stream: true)
            } catch { respond(404) }
        }
        private func respond(_ status: Int, length: UInt64 = 0, extra: String = "", stream: Bool = false) {
            let reason = [200: "OK", 206: "Partial Content", 404: "Not Found",
                          405: "Method Not Allowed", 416: "Range Not Satisfiable", 431: "Request Header Fields Too Large"][status] ?? "Error"
            let text = "HTTP/1.1 \(status) \(reason)\r\nContent-Length: \(length)\r\nConnection: close\r\nCache-Control: no-store\r\n\(extra)\r\n"
            connection.send(content: Data(text.utf8), completion: .contentProcessed { [weak self] error in
                guard let self else { return }
                if error != nil || !stream { self.finish() }
                else { self.sendChunk() }
            })
        }
        private func sendChunk() {
            guard !finished else { return }
            guard remaining > 0 else { finish(); return }
            do {
                guard let data = try handle?.read(upToCount: Int(min(remaining, 128 * 1024))), !data.isEmpty else { finish(); return }
                remaining -= UInt64(data.count)
                connection.send(content: data, completion: .contentProcessed { [weak self] error in
                    if error != nil { self?.finish() } else { self?.sendChunk() }
                })
            } catch { finish() }
        }
    }
}
