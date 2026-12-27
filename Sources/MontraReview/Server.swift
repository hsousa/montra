import Foundation
import MontraCore
import Network

/// Serves the live preview to this Mac only, and takes crop changes from it. The address holds a secret, so no other
/// page or user can read the images or change a file.
public final class Server: Sendable {
    public struct CropChange: Decodable, Sendable {
        public var set: String, slide: Int, layer: String, crop: [Double]
        /// For this locale alone.
        public var locale: String?
    }

    public let address: String
    private let listener: NWListener
    private let root: URL
    private let secret: String
    private let save: @Sendable (CropChange) throws -> Void

    /// - root: `.montra`.
    public init(root: URL, save: @escaping @Sendable (CropChange) throws -> Void) throws {
        let failed = MontraError(.runFailed, "can't serve the preview on this Mac", fix: "Run it again.")
        (self.root, self.save) = (root.resolvingSymlinksInPath(), save)
        secret = UUID().uuidString.lowercased()
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { state in
            switch state { case .ready, .failed, .cancelled: ready.signal(); default: break }
        }
        let accept = Accept()
        listener.newConnectionHandler = { accept.handle?($0) }
        // Its own, since work that blocks can fill the shared one for seconds.
        let queue = DispatchQueue(label: "montra.preview")
        listener.start(queue: queue)
        guard ready.wait(timeout: .now() + 5) == .success, let port = listener.port, port.rawValue != 0 else { throw failed }
        address = "http://127.0.0.1:\(port.rawValue)/\(secret)/review/index.html"
        accept.handle = { [weak self] connection in
            connection.start(queue: queue)
            self?.read(connection, Data())
        }
    }

    deinit { listener.cancel() }

    /// Set once `self` is complete.
    private final class Accept: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: (@Sendable (NWConnection) -> Void)?
        var handle: (@Sendable (NWConnection) -> Void)? {
            get { lock.withLock { stored } }
            set { lock.withLock { stored = newValue } }
        }
    }

    private func read(_ connection: NWConnection, _ before: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [self] data, _, done, error in
            let all = before + (data ?? Data())
            if let response = respond(to: all) {
                connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
            } else if done || error != nil || all.count > 100_000 {
                connection.cancel()
            } else {
                read(connection, all)
            }
        }
    }

    /// Nil until the whole request is here.
    func respond(to request: Data) -> Data? {
        guard let split = request.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let head = String(decoding: request[..<split.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let body = request[split.upperBound...]
        let length = head.dropFirst().first { $0.lowercased().hasPrefix("content-length:") }
            .flatMap { Int($0.dropFirst(15).trimmingCharacters(in: .whitespaces)) } ?? 0
        if body.count < length { return nil }

        let words = head[0].split(separator: " ").map(String.init)
        guard words.count == 3, let path = words[1].split(separator: "?").first.flatMap({ String($0).removingPercentEncoding }) else { return Self.reply(400) }
        let parts = path.split(separator: "/").map(String.init)
        guard parts.first == secret else { return Self.reply(404) }
        switch (words[0], Array(parts.dropFirst())) {
        case ("POST", ["crop"]):
            do {
                try save(try JSONDecoder().decode(CropChange.self, from: body))
                return Self.reply(204)
            } catch {
                return Self.reply(400, "text/plain; charset=utf-8", Data(((error as? MontraError)?.message ?? "not a crop").utf8))
            }
        case ("GET", let file) where ["review", "out", "raw"].contains(file.first) && !file.contains(".."):
            let url = root.appending(path: file.joined(separator: "/")).resolvingSymlinksInPath()
            guard url.path.hasPrefix(root.path + "/"), let data = try? Data(contentsOf: url) else { return Self.reply(404) }
            let type = ["html": "text/html; charset=utf-8", "png": "image/png", "mp4": "video/mp4", "wav": "audio/wav", "txt": "text/plain"][url.pathExtension] ?? "application/octet-stream"
            let asked = head.dropFirst().first { $0.lowercased().hasPrefix("range:") }?.dropFirst(6).trimmingCharacters(in: .whitespaces)
            switch asked.flatMap({ Self.part($0, of: data.count) }) {
            case nil: return Self.reply(200, type, data, "Accept-Ranges: bytes\r\n")
            case .outside: return Self.reply(416, type, Data(), "Content-Range: bytes */\(data.count)\r\n")
            case .bytes(let part):
                return Self.reply(206, type, data.subdata(in: part), "Content-Range: bytes \(part.lowerBound)-\(part.upperBound - 1)/\(data.count)\r\n")
            }
        default: return Self.reply(404)
        }
    }

    private enum Part { case bytes(Range<Int>), outside }

    /// What a `Range` header asks for: browsers use it to load and seek videos. Nil for one that isn't
    /// understood, or asks for several parts: the whole file is a right answer to those.
    private static func part(_ asked: String, of size: Int) -> Part? {
        guard let match = asked.wholeMatch(of: /(?i:bytes)=([0-9]*)-([0-9]*)/) else { return nil }
        if match.1.isEmpty {
            guard let last = Int(match.2) else { return nil }
            return last > 0 && size > 0 ? .bytes(max(size - last, 0)..<size) : .outside
        }
        guard let first = Int(match.1) else { return nil }
        var end = size
        if !match.2.isEmpty {
            guard let last = Int(match.2), last >= first else { return nil }
            if last < size { end = last + 1 }
        }
        return first < size ? .bytes(first..<end) : .outside
    }

    private static func reply(_ status: Int, _ type: String = "text/plain", _ body: Data = Data(), _ more: String = "") -> Data {
        Data("HTTP/1.1 \(status) \(status < 300 ? "OK" : "Error")\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\n\(more)Cache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\n\r\n".utf8) + body
    }
}
