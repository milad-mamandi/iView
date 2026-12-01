import AppKit
import CoreImage
import Network

/// Phone Mode: a tiny local web server so answers can be read on a phone next to the laptop,
/// fully off-screen. The URL contains a random token; only devices on your network with the
/// link (shown as a QR code) can connect.
@MainActor
final class PhoneServer {
    private(set) var url: URL?
    private var listener: NWListener?
    private var streams: [ObjectIdentifier: NWConnection] = [:]
    private var lastPayload = ""
    private var pollTimer: Timer?
    private let token = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16).lowercased()
    private let snapshot: @MainActor () -> [String: Any]
    private let perform: @MainActor (String) -> Void
    /// Called once the listener accepts connections (the URL is valid from then on).
    var onReady: (@MainActor () -> Void)?
    /// Called when the listener can't run, e.g. port 8765 is already in use.
    var onFailure: (@MainActor (String) -> Void)?

    init(snapshot: @escaping @MainActor () -> [String: Any], perform: @escaping @MainActor (String) -> Void) {
        self.snapshot = snapshot
        self.perform = perform
    }

    var isRunning: Bool { listener != nil }
    /// Path prefix every request must use, e.g. "/p/<token>/".
    var basePath: String { "/p/\(token)/" }

    func start() throws {
        guard listener == nil else { return }
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        let listener = try NWListener(using: params, on: 8765)
        listener.newConnectionHandler = { [weak self] conn in
            Task { @MainActor in self?.accept(conn) }
        }
        listener.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                guard let self else { return }
                switch state {
                case .ready:
                    if let ip = Self.lanAddress() { self.url = URL(string: "http://\(ip):8765/p/\(self.token)/") }
                    self.onReady?()
                case .failed(let error):
                    self.stop()
                    self.onFailure?(error.localizedDescription)
                default: break
                }
            }
        }
        listener.start(queue: .main)
        self.listener = listener
        pollTimer = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.pushIfChanged() }
        }
    }

    func stop() {
        pollTimer?.invalidate()
        pollTimer = nil
        streams.values.forEach { $0.cancel() }
        streams = [:]
        listener?.cancel()
        listener = nil
        url = nil
    }

    // MARK: HTTP

    private func accept(_ conn: NWConnection) {
        conn.start(queue: .main)
        conn.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, _, _ in
            guard let data, let request = String(data: data, encoding: .utf8) else { conn.cancel(); return }
            Task { @MainActor in self?.route(request, conn) }
        }
    }

    private func route(_ request: String, _ conn: NWConnection) {
        let firstLine = request.components(separatedBy: "\r\n").first ?? ""
        let parts = firstLine.split(separator: " ")
        guard parts.count >= 2 else { return respond(conn, 400, "text/plain", "Bad request") }
        let method = String(parts[0])
        let path = String(parts[1])
        let prefix = "/p/\(token)/"
        guard path.hasPrefix(prefix) else { return respond(conn, 404, "text/plain", "Not found") }
        let rest = String(path.dropFirst(prefix.count))
        switch (method, rest) {
        case ("GET", ""), ("GET", "index.html"):
            respond(conn, 200, "text/html; charset=utf-8", Self.page)
        case ("GET", "events"):
            let head = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-cache\r\nConnection: keep-alive\r\n\r\n"
            conn.send(content: Data(head.utf8), completion: .contentProcessed { _ in })
            streams[ObjectIdentifier(conn)] = conn
            conn.stateUpdateHandler = { [weak self] state in
                switch state {
                case .failed, .cancelled: Task { @MainActor in self?.streams[ObjectIdentifier(conn)] = nil }
                default: break
                }
            }
            send(lastPayload.isEmpty ? payload() : lastPayload, to: conn)
        case ("POST", let r) where r.hasPrefix("action/"):
            perform(String(r.dropFirst("action/".count)))
            respond(conn, 204, "text/plain", "")
        default:
            respond(conn, 404, "text/plain", "Not found")
        }
    }

    private func respond(_ conn: NWConnection, _ status: Int, _ type: String, _ body: String) {
        let reason = [200: "OK", 204: "No Content", 400: "Bad Request", 404: "Not Found"][status] ?? "OK"
        let bytes = Data(body.utf8)
        let head = "HTTP/1.1 \(status) \(reason)\r\nContent-Type: \(type)\r\nContent-Length: \(bytes.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
        conn.send(content: Data(head.utf8) + bytes, completion: .contentProcessed { _ in conn.cancel() })
    }

    // MARK: Events

    private func payload() -> String {
        let obj = snapshot()
        guard let data = try? JSONSerialization.data(withJSONObject: obj) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    private func pushIfChanged() {
        guard !streams.isEmpty else { return }
        let p = payload()
        guard p != lastPayload else { return }
        lastPayload = p
        for conn in streams.values { send(p, to: conn) }
    }

    private func send(_ json: String, to conn: NWConnection) {
        conn.send(content: Data("data: \(json)\n\n".utf8), completion: .contentProcessed { _ in })
    }

    // MARK: Helpers

    static func lanAddress() -> String? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }
        var candidates: [(String, String)] = []
        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let ifa = ptr.pointee
            guard let addr = ifa.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
                  (ifa.ifa_flags & UInt32(IFF_UP)) != 0, (ifa.ifa_flags & UInt32(IFF_LOOPBACK)) == 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
            candidates.append((String(cString: ifa.ifa_name), String(cString: host)))
        }
        return (candidates.first { $0.0 == "en0" } ?? candidates.first { $0.0.hasPrefix("en") } ?? candidates.first)?.1
    }

    static func qrCode(for string: String, size: CGFloat = 260) -> NSImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(string.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        let scale = size / output.extent.width
        let scaled = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let rep = NSCIImageRep(ciImage: scaled)
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return image
    }

    /// The phone page: dark, large text, live via SSE, with remote buttons.
    static let page = """
    <!doctype html><html><head><meta charset="utf-8">
    <meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
    <meta name="apple-mobile-web-app-capable" content="yes"><title>iView</title>
    <style>
    :root{color-scheme:dark}*{box-sizing:border-box}
    body{margin:0;font:17px/1.45 -apple-system,system-ui,sans-serif;background:#0d0f12;color:#eef1f5;padding:14px 16px 110px}
    .q{font-weight:600;font-size:15px;color:#9fb3c8;margin:4px 0 10px}
    .mode{display:inline-block;font-size:11px;font-weight:700;letter-spacing:.04em;color:#7cc0ff;background:#16314d;border-radius:99px;padding:2px 8px;margin-right:6px}
    .say{background:#122436;border-radius:10px;padding:10px 12px;margin-bottom:12px}
    .say b{display:block;font-size:11px;color:#7cc0ff;letter-spacing:.06em}
    .inv{color:#ffbd66}.src{color:#86c8ff}
    pre{background:#000;border-radius:8px;padding:10px;overflow-x:auto;font-size:13px}
    h3{color:#7cc0ff;font-size:15px;margin:14px 0 4px}
    .status{color:#6b7785;font-size:13px}
    .bar{position:fixed;left:0;right:0;bottom:0;display:flex;gap:8px;padding:10px 12px calc(10px + env(safe-area-inset-bottom));background:#0d0f12ee;border-top:1px solid #222}
    button{flex:1;font:600 15px system-ui;color:#fff;background:#24303d;border:0;border-radius:10px;padding:12px 4px}
    button.primary{background:#2f6fb0}
    </style></head><body>
    <div class="status" id="status">Connecting…</div>
    <div class="q" id="q"></div><div id="instant"></div><div id="full"></div>
    <div class="bar"><button onclick="act('prev')">‹</button><button class="primary" onclick="act('answer')">Answer</button>
    <button onclick="act('screen')">Screen</button><button onclick="act('recap')">Recap</button><button onclick="act('flag')">⚑</button><button onclick="act('next')">›</button></div>
    <script>
    const esc=s=>s.replace(/&/g,'&amp;').replace(/</g,'&lt;').replace(/>/g,'&gt;');
    function fmt(t){
      let parts=t.split(/```/);
      return parts.map((p,i)=>{
        if(i%2){return '<pre>'+esc(p.replace(/^\\w*\\n/,''))+'</pre>'}
        let h=esc(p).replace(/⟦([^⟧]*)⟧/g,'<span class="inv">$1</span>').replace(/⟪([^⟫]*)⟫/g,'<span class="src">$1</span>')
          .replace(/\\*\\*([^*]+)\\*\\*/g,'<b>$1</b>').replace(/^#+ (.*)$/gm,'<h3>$1</h3>');
        return h.replace(/\\n/g,'<br>');
      }).join('');
    }
    function act(a){fetch('action/'+a,{method:'POST'})}
    function connect(){
      const es=new EventSource('events');
      es.onmessage=e=>{const d=JSON.parse(e.data);
        document.getElementById('status').textContent=d.status||'';
        document.getElementById('q').innerHTML=d.question?('<span class="mode">'+esc(d.mode||'')+'</span>'+esc(d.question)):'';
        document.getElementById('instant').innerHTML=d.instant?('<div class="say"><b>SAY FIRST</b>'+fmt(d.instant)+'</div>'):'';
        document.getElementById('full').innerHTML=fmt(d.full||'');};
      es.onerror=()=>{document.getElementById('status').textContent='Reconnecting…';es.close();setTimeout(connect,1500)};
    }
    connect();
    </script></body></html>
    """
}
