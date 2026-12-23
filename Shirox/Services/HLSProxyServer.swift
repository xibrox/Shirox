import Darwin
import Foundation
import Network

final class HLSProxyServer: @unchecked Sendable {
    static let shared = HLSProxyServer()

    private var listener: NWListener?
    // Changes only while the proxy is down — tests move it, clear of a copy of the app running
    // in a simulator on the same Mac, which shares its ports.
    var port: NWEndpoint.Port = 8_765
    private var proxyHeaders: [String: String] = [:]
    private(set) var isRunning = false
    private let listenerQueue = DispatchQueue(label: "com.shirox.hlsproxy", qos: .userInitiated)
    private var readyContinuations: [CheckedContinuation<Void, Never>] = []

    /// In every URL this server hands out, and asked for in every request: other apps on the
    /// device can reach it too, and it reads files.
    private let token = UUID().uuidString

    private init() {}

    /// Starts the server (if not already running) and suspends until the listener is ready.
    func startAndWait(headers: [String: String]) async {
        self.proxyHeaders = headers
        if isRunning { return }
        await withCheckedContinuation { continuation in
            readyContinuations.append(continuation)
            guard listener == nil else { return }
            startListener()
        }
    }

    func start(headers: [String: String]) {
        self.proxyHeaders = headers
        guard !isRunning, listener == nil else { return }
        startListener()
    }

    private func startListener() {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        // This device only: without it the whole network could ask for the app's files.
        params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: port)

        do {
            let l = try NWListener(using: params)
            l.stateUpdateHandler = { [weak self, weak l] state in
                // Ignore late callbacks from a listener we've already replaced via restart() —
                // a stale `.cancelled`/`.failed` must not clear isRunning for the live listener.
                guard let self, let l, self.listener === l else { return }
                switch state {
                case .ready:
                    self.isRunning = true
                    Logger.shared.log("[Proxy] Ready on 127.0.0.1:\(self.port.rawValue)", type: "Stream")
                    let waiting = self.readyContinuations
                    self.readyContinuations.removeAll()
                    waiting.forEach { $0.resume() }
                case .failed(let error):
                    Logger.shared.log("[Proxy] Listener failed: \(error)", type: "Error")
                    self.isRunning = false
                    self.listener = nil
                    let waiting = self.readyContinuations
                    self.readyContinuations.removeAll()
                    waiting.forEach { $0.resume() }
                case .cancelled:
                    self.isRunning = false
                default:
                    break
                }
            }
            l.newConnectionHandler = { [weak self] conn in
                self?.handle(conn)
            }
            l.start(queue: listenerQueue)
            self.listener = l
        } catch {
            let msg = "[Proxy] Start failed: \(error)"
            Logger.shared.log(msg, type: "Error")
            let waiting = readyContinuations
            readyContinuations.removeAll()
            waiting.forEach { $0.resume() }
        }
    }

    func stop() {
        Logger.shared.log("[Proxy] Stopping server", type: "Stream")
        listener?.cancel()
        listener = nil
        isRunning = false
    }

    /// Tears down the current listener and starts a fresh one, suspending until it's ready.
    /// A long app suspension kills the proxy's loopback sockets (and can leave the listener
    /// dead while `isRunning` still reads stale-true), wedging downloaded HLS playback. A
    /// plain `startAndWait` no-ops in that state; restarting guarantees a live server before
    /// the player opens new connections.
    func restartAndWait(headers: [String: String]) async {
        stop()
        await startAndWait(headers: headers)
    }

    func proxyURL(for url: URL) -> URL? {
        var c = URLComponents()
        c.scheme = "http"
        c.host = "127.0.0.1"
        c.port = Int(port.rawValue)
        c.path = "/proxy"
        c.queryItems = [URLQueryItem(name: "url", value: url.absoluteString), URLQueryItem(name: "t", value: token)]
        return c.url
    }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: listenerQueue)
        receiveRequest(on: connection)
    }

    private func receiveRequest(on connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8_192) { [weak self] data, _, _, _ in
            guard let self = self, let data = data, let requestText = String(data: data, encoding: .utf8) else {
                connection.cancel()
                return
            }
            
            let lines = requestText.components(separatedBy: "\r\n")
            guard let firstLine = lines.first else { connection.cancel(); return }
            let parts = firstLine.components(separatedBy: " ")
            guard parts.count >= 2 else { connection.cancel(); return }
            
            let method = parts[0]
            let path = parts[1]
            
            guard let urlComp = URLComponents(string: "http://localhost" + path),
                  let urlValue = urlComp.queryItems?.first(where: { $0.name == "url" })?.value,
                  let targetURL = URL(string: urlValue) else {
                self.sendSimpleResponse(connection, status: 400)
                return
            }
            guard urlComp.queryItems?.first(where: { $0.name == "t" })?.value == self.token else {
                self.sendSimpleResponse(connection, status: 403)
                return
            }
            
            var range: String?
            for line in lines where line.lowercased().hasPrefix("range:") {
                range = line.components(separatedBy: ":").last?.trimmingCharacters(in: .whitespaces)
                break
            }
            
            Task {
                if targetURL.isFileURL {
                    await self.serveLocal(targetURL, connection: connection, range: range, isHead: method == "HEAD")
                } else {
                    await self.serveRemote(targetURL, connection: connection)
                }
                self.receiveRequest(on: connection)
            }
        }
    }

    private func serveLocal(_ url: URL, connection: NWConnection, range: String?, isHead: Bool) async {
        let isManifest = url.pathExtension.lowercased() == "m3u8"
        
        if isManifest, let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .utf8) {
            // Rewrite manifest to proxy local segments
            let rewritten = rewriteLocalManifest(text, baseURL: url)
            let body = rewritten.data(using: .utf8) ?? data
            sendData(body, contentType: "application/x-mpegURL", connection: connection)
            return
        }
        
        guard let attr = try? FileManager.default.attributesOfItem(atPath: url.path),
              let fileSize = attr[.size] as? Int64 else {
            sendSimpleResponse(connection, status: 404)
            return
        }
        
        var start: Int64 = 0
        var end: Int64 = fileSize - 1
        var isPartial = false
        if let range = range, range.hasPrefix("bytes="), let r = parseRange(range, size: fileSize) {
            start = r.0; end = r.1; isPartial = true
        }
        
        let length = end - start + 1
        let status = isPartial ? "206 Partial Content" : "200 OK"
        var header = "HTTP/1.1 \(status)\r\nContent-Type: \(getMimeType(for: url.pathExtension))\r\nContent-Length: \(length)\r\nAccept-Ranges: bytes\r\n"
        if isPartial { header += "Content-Range: bytes \(start)-\(end)/\(fileSize)\r\n" }
        header += "\r\n"
        
        let seekOffset = UInt64(start)
        connection.send(content: header.data(using: .utf8), completion: .contentProcessed({ _ in
            if isHead { return }
            if let handle = try? FileHandle(forReadingFrom: url) {
                try? handle.seek(toOffset: seekOffset)
                self.streamFile(handle, connection: connection, remaining: length)
            }
        }))
    }

    private func rewriteLocalManifest(_ text: String, baseURL: URL) -> String {
        let folderURL = baseURL.deletingLastPathComponent()
        func proxied(_ fileName: String) -> String? {
            proxyURL(for: folderURL.appendingPathComponent(fileName))?.absoluteString
        }
        return text.components(separatedBy: .newlines).map { line -> String in
            let tr = line.trimmingCharacters(in: .whitespaces)
            // fMP4 init segment: rewrite the quoted URI in #EXT-X-MAP so AVPlayer fetches it
            // through the proxy too — a relative "init.mp4" would otherwise resolve against the
            // proxy's /proxy path and lose the ?url= query, 404ing the init segment.
            if tr.hasPrefix("#EXT-X-MAP:"), let r = tr.range(of: "URI=\"") {
                let afterQuote = r.upperBound
                guard let closing = tr[afterQuote...].firstIndex(of: "\"") else { return line }
                let uri = String(tr[afterQuote..<closing])
                guard let mapped = proxied(uri) else { return line }
                return "#EXT-X-MAP:URI=\"\(mapped)\""
            }
            // A download with separate audio has a local master naming its audio playlist here;
            // the rest of the line (group, name, default) stays as written.
            if tr.hasPrefix("#EXT-X-MEDIA:"), let r = tr.range(of: "URI=\"") {
                let afterQuote = r.upperBound
                guard let closing = tr[afterQuote...].firstIndex(of: "\""),
                      let mapped = proxied(String(tr[afterQuote..<closing])) else { return line }
                return tr.replacingCharacters(in: afterQuote..<closing, with: mapped)
            }
            guard !tr.isEmpty && !tr.hasPrefix("#") else { return line }
            let segURL = folderURL.appendingPathComponent(tr)
            return proxyURL(for: segURL)?.absoluteString ?? line
        }.joined(separator: "\n")
    }

    private func streamFile(_ handle: FileHandle, connection: NWConnection, remaining: Int64) {
        final class StreamState: @unchecked Sendable { var left: Int64; init(_ v: Int64) { left = v } }
        let state = StreamState(remaining)
        let chunk = Int64(128 * 1_024)
        @Sendable func sendNext() {
            guard state.left > 0 else { try? handle.close(); return }
            let toRead = min(state.left, chunk)
            if let data = try? handle.read(upToCount: Int(toRead)), !data.isEmpty {
                state.left -= Int64(data.count)
                connection.send(content: data, isComplete: false, completion: .contentProcessed({ error in
                    if error == nil { sendNext() } else { try? handle.close() }
                }))
            } else { try? handle.close() }
        }
        sendNext()
    }

    private func serveRemote(_ url: URL, connection: NWConnection) async {
        var req = URLRequest(url: url)
        proxyHeaders.forEach { req.setValue($1, forHTTPHeaderField: $0) }
        if let (data, res) = try? await URLSession.shared.data(for: req) {
            let mime = (res as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type") ?? "application/octet-stream"
            sendData(data, contentType: mime, connection: connection)
        } else {
            sendSimpleResponse(connection, status: 502)
        }
    }

    private func sendData(_ data: Data, contentType: String, connection: NWConnection) {
        let h = "HTTP/1.1 200 OK\r\nContent-Type: \(contentType)\r\nContent-Length: \(data.count)\r\n\r\n"
        var resp = Data(h.utf8)
        resp.append(data)
        connection.send(content: resp, completion: .contentProcessed({ _ in }))
    }

    private func sendSimpleResponse(_ connection: NWConnection, status: Int) {
        let r = "HTTP/1.1 \(status) Error\r\nContent-Length: 0\r\n\r\n"
        connection.send(content: r.data(using: .utf8), completion: .contentProcessed({ _ in }))
    }

    private func parseRange(_ r: String, size: Int64) -> (Int64, Int64)? {
        let val = r.replacingOccurrences(of: "bytes=", with: "").components(separatedBy: "-")
        guard let s = Int64(val[0]) else { return nil }
        // An end that isn't a number makes the whole header unusable, like a bad start.
        guard val.count > 1 && !val[1].isEmpty else { return (s, size - 1) }
        guard let e = Int64(val[1]) else { return nil }
        return (s, e)
    }

    private func getMimeType(for ext: String) -> String {
        switch ext.lowercased() {
        case "mp4": return "video/mp4"
        case "m4s": return "video/iso.segment" // fMP4/CMAF media segment
        case "ts": return "video/mp2t"
        case "m3u8": return "application/x-mpegURL"
        // Packed audio from a download whose audio came as its own rendition.
        case "aac": return "audio/aac"
        case "mp3": return "audio/mpeg"
        case "ac3": return "audio/ac3"
        case "ec3": return "audio/eac3"
        default: return "application/octet-stream"
        }
    }
}
