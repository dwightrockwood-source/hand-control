// WebServer.swift — localhost-only servers (Network.framework, no dependencies):
//   http://localhost:8744/       game pages + /status + POST /gesture
//   ws://localhost:8745/track    games send camera frames, get Vision landmarks back
import Foundation
import Network

final class WebServer {
    static let httpPort: UInt16 = 8744
    static let wsPort: UInt16 = 8745
    static let allowedOrigins: Set<String> = ["http://localhost:8744", "http://127.0.0.1:8744"]

    let root: URL
    private let queue = DispatchQueue(label: "handcontrol.http", attributes: .concurrent)
    private let visionQueue = DispatchQueue(label: "handcontrol.vision")
    private let tracker = VisionTracker()
    private var http: NWListener?
    private var ws: NWListener?
    private let lock = NSLock()
    private var clients = 0

    var statusJSON: () -> [String: Any] = { [:] }
    var onGesture: (GestureAction) -> String? = { _ in "not ready" }
    var onClientsChanged: (Int) -> Void = { _ in }

    init(root: URL) { self.root = root }

    private static func loopback(_ port: UInt16, _ params: NWParameters) -> NWParameters {
        params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port)!)
        params.allowLocalEndpointReuse = true
        return params
    }

    func start(onError: @escaping (String) -> Void) {
        do {
            let h = try NWListener(using: WebServer.loopback(WebServer.httpPort, .tcp))
            h.newConnectionHandler = { [weak self] c in self?.handleHTTP(c) }
            h.stateUpdateHandler = { st in if case .failed(let e) = st { onError("Port 8744 busy (\(e)). Is the old python control_server.py still running?") } }
            h.start(queue: queue); http = h

            let p = NWParameters.tcp
            let o = NWProtocolWebSocket.Options()
            o.autoReplyPing = true
            o.maximumMessageSize = 8 << 20
            o.setClientRequestHandler(queue) { _, headers in
                let origin = headers.first { $0.name.lowercased() == "origin" }?.value ?? ""
                // Only our own pages may use the camera tracker.
                return NWProtocolWebSocket.Response(status: WebServer.allowedOrigins.contains(origin) ? .accept : .reject,
                                                    subprotocol: nil)
            }
            p.defaultProtocolStack.applicationProtocols.insert(o, at: 0)
            let w = try NWListener(using: WebServer.loopback(WebServer.wsPort, p))
            w.newConnectionHandler = { [weak self] c in self?.handleWS(c) }
            w.stateUpdateHandler = { st in if case .failed(let e) = st { onError("Port 8745 busy (\(e)).") } }
            w.start(queue: queue); ws = w
        } catch {
            onError("Couldn't start local server: \(error.localizedDescription)")
        }
    }

    // MARK: HTTP

    private func handleHTTP(_ c: NWConnection) {
        c.start(queue: queue)
        receiveRequest(c, buffer: Data())
    }

    private func receiveRequest(_ c: NWConnection, buffer: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, err in
            guard let self = self else { return }
            var buf = buffer
            if let d = data { buf.append(d) }
            if err != nil || buf.count > 1 << 20 { c.cancel(); return }
            guard let headEnd = buf.range(of: Data("\r\n\r\n".utf8)) else {
                if done { c.cancel() } else { self.receiveRequest(c, buffer: buf) }
                return
            }
            let head = String(decoding: buf[..<headEnd.lowerBound], as: UTF8.self)
            var lines = head.components(separatedBy: "\r\n")
            let reqLine = lines.removeFirst().split(separator: " ")
            guard reqLine.count >= 2 else { c.cancel(); return }
            var headers: [String: String] = [:]
            for l in lines { if let i = l.firstIndex(of: ":") { headers[l[..<i].lowercased()] = l[l.index(after: i)...].trimmingCharacters(in: .whitespaces) } }
            let need = Int(headers["content-length"] ?? "0") ?? 0
            let body = buf[headEnd.upperBound...]
            if body.count < need && !done { self.receiveRequest(c, buffer: buf); return }
            self.respond(c, method: String(reqLine[0]), path: String(reqLine[1]), headers: headers, body: Data(body.prefix(need)))
        }
    }

    private func send(_ c: NWConnection, _ code: Int, _ type: String, _ body: Data) {
        let reason = [200: "OK", 400: "Bad Request", 403: "Forbidden", 404: "Not Found", 405: "Method Not Allowed"][code] ?? "OK"
        var h = "HTTP/1.1 \(code) \(reason)\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\n"
        h += "Cache-Control: no-store\r\nConnection: close\r\nX-Content-Type-Options: nosniff\r\n\r\n"
        var out = Data(h.utf8); out.append(body)
        c.send(content: out, completion: .contentProcessed { _ in c.cancel() })
    }

    private func sendJSON(_ c: NWConnection, _ code: Int, _ obj: [String: Any]) {
        send(c, code, "application/json", (try? JSONSerialization.data(withJSONObject: obj)) ?? Data("{}".utf8))
    }

    static let types = ["html": "text/html; charset=utf-8", "js": "text/javascript; charset=utf-8",
                        "css": "text/css", "json": "application/json", "png": "image/png", "svg": "image/svg+xml",
                        "jpg": "image/jpeg", "mp3": "audio/mpeg", "wav": "audio/wav", "ico": "image/x-icon"]

    private func respond(_ c: NWConnection, method: String, path rawPath: String, headers: [String: String], body: Data) {
        let path = (rawPath.components(separatedBy: "?").first ?? "/").removingPercentEncoding ?? "/"
        if method == "POST" {
            // A random website could POST to localhost — only our own pages may trigger actions.
            guard WebServer.allowedOrigins.contains(headers["origin"] ?? "") else { sendJSON(c, 403, ["ok": false, "error": "forbidden origin"]); return }
            guard path == "/gesture" else { sendJSON(c, 404, ["ok": false, "error": "unknown endpoint"]); return }
            guard let obj = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] else { sendJSON(c, 400, ["ok": false, "error": "bad JSON"]); return }
            let name = obj["action"] as? String ?? ""
            if name == "keepback" { sendJSON(c, 200, ["ok": true]); return }   // old page option, no longer needed
            guard let a = GestureAction(rawValue: name) else { sendJSON(c, 400, ["ok": false, "error": "unknown action: \(name)"]); return }
            if let err = onGesture(a) { sendJSON(c, 200, ["ok": false, "error": err]) } else { sendJSON(c, 200, ["ok": true]) }
            return
        }
        guard method == "GET" || method == "HEAD" else { sendJSON(c, 405, ["ok": false, "error": "method not allowed"]); return }
        if path == "/status" { sendJSON(c, 200, statusJSON()); return }
        var rel = path == "/" ? "index.html" : String(path.drop(while: { $0 == "/" }))
        if rel.hasSuffix("/") { rel += "index.html" }
        let file = root.appendingPathComponent(rel).standardizedFileURL
        guard file.path.hasPrefix(root.standardizedFileURL.path + "/"), let data = try? Data(contentsOf: file) else {
            send(c, 404, "text/plain", Data("Not found".utf8)); return
        }
        send(c, 200, WebServer.types[file.pathExtension.lowercased()] ?? "application/octet-stream", method == "HEAD" ? Data() : data)
    }

    // MARK: WebSocket tracker

    private func handleWS(_ c: NWConnection) {
        var counted = false
        c.stateUpdateHandler = { [weak self] st in
            guard let self = self else { return }
            switch st {
            case .ready:
                if !counted { counted = true; self.bump(+1) }
            case .failed, .cancelled:
                if counted { counted = false; self.bump(-1) }
            default: break
            }
        }
        c.start(queue: queue)
        receiveWS(c)
    }

    private func bump(_ d: Int) {
        lock.lock(); clients += d; let n = clients; lock.unlock()
        DispatchQueue.main.async { self.onClientsChanged(n) }
    }

    var clientCount: Int { lock.lock(); defer { lock.unlock() }; return clients }

    private func receiveWS(_ c: NWConnection) {
        c.receiveMessage { [weak self] data, ctx, _, err in
            guard let self = self else { return }
            if err != nil { c.cancel(); return }
            let meta = ctx?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata
            if meta?.opcode == .close { c.cancel(); return }
            if let d = data, meta?.opcode == .binary, d.count > 6 {
                let bytes = [UInt8](d.prefix(6))
                let mode = bytes[0], maxN = Int(max(1, min(4, bytes[1])))
                let id = UInt32(bytes[2]) | UInt32(bytes[3]) << 8 | UInt32(bytes[4]) << 16 | UInt32(bytes[5]) << 24
                let jpeg = d.subdata(in: (d.startIndex + 6)..<d.endIndex)
                self.visionQueue.async {
                    let t0 = Date()
                    let items = self.tracker.process(jpeg: jpeg, mode: mode, max: maxN)
                    let json = VisionTracker.json(id: id, items: items, ms: Date().timeIntervalSince(t0) * 1000)
                    let m = NWProtocolWebSocket.Metadata(opcode: .text)
                    c.send(content: json, contentContext: NWConnection.ContentContext(identifier: "r", metadata: [m]),
                           isComplete: true, completion: .contentProcessed { _ in })
                }
            }
            self.receiveWS(c)
        }
    }
}
