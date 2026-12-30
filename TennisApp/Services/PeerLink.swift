import CryptoKit
import Foundation
import Network
import TennisCore

/// Nối thẳng hai iPhone, không cần internet. Máy chính chờ, máy phụ tự tìm. Hai máy chung Wi-Fi hoặc điểm phát sóng
/// thì đi qua đó, không thì nối trực tiếp. Mã 4 số dùng làm khoá nên máy ở sân bên cạnh không nối nhầm được.
final class PeerLink: @unchecked Sendable {   // mọi biến chỉ đụng tới trên `queue`
    enum State: Equatable, Sendable { case searching, connected, noPermission }

    /// Gọi từ hàng đợi riêng. `received`: giờ máy này lúc gói tới.
    var onState: (@Sendable (State) -> Void)?
    var onPacket: (@Sendable (LivePacket, _ received: Double) -> Void)?

    private static let service = "_tennisdoi._tcp"
    private let isMain: Bool, code: String
    private let queue = DispatchQueue(label: "noi-may", qos: .userInitiated)
    private var listener: NWListener?
    private var browser: NWBrowser?
    private var connection: NWConnection?
    /// Các kết nối đang bắt tay, chưa biết có đúng mã không.
    private var trying: [NWConnection] = []
    private var buffer = Data()
    private var lastHeard = 0.0
    private var timer: DispatchSourceTimer?
    private var isClosed = false

    static var now: Double { ProcessInfo.processInfo.systemUptime }

    init(isMain: Bool, code: String) {
        self.isMain = isMain
        self.code = code
    }

    func start() {
        queue.async {
            self.onState?(.searching)
            self.open()
            let t = DispatchSource.makeTimerSource(queue: self.queue)
            t.schedule(deadline: .now() + 1, repeating: 1)
            t.setEventHandler { [weak self] in self?.tick() }
            t.resume()
            self.timer = t
        }
    }

    func close() {
        queue.async {
            self.isClosed = true
            self.timer?.cancel()
            self.listener?.cancel()
            self.browser?.cancel()
            self.trying.forEach { $0.cancel() }
            self.trying = []
            // Chờ gói cuối đi hết rồi mới ngắt.
            let last = self.connection
            self.connection = nil
            self.queue.asyncAfter(deadline: .now() + 0.5) { last?.cancel() }
        }
    }

    func send(_ packet: LivePacket) {
        queue.async { self.write(packet) }
    }

    private func write(_ packet: LivePacket) {
        guard let connection, let data = try? packet.framed() else { return }
        connection.send(content: data, completion: .contentProcessed { _ in })
    }

    private func parameters() -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let key = HMAC<SHA256>.authenticationCode(for: Data("tennis-hai-may".utf8), using: SymmetricKey(data: Data(code.utf8)))
        let secret = key.withUnsafeBytes { DispatchData(bytes: $0) }, name = Data("tennis".utf8).withUnsafeBytes { DispatchData(bytes: $0) }
        sec_protocol_options_add_pre_shared_key(tls.securityProtocolOptions, secret as __DispatchData, name as __DispatchData)
        sec_protocol_options_append_tls_ciphersuite(tls.securityProtocolOptions, tls_ciphersuite_t(rawValue: UInt16(TLS_PSK_WITH_AES_128_GCM_SHA256))!)
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = 6
        let p = NWParameters(tls: tls, tcp: tcp)
        p.includePeerToPeer = true
        p.serviceClass = .responsiveData
        return p
    }

    private func open() {
        guard !isClosed, connection == nil else { return }
        if isMain {
            guard listener == nil, let l = try? NWListener(using: parameters()) else { return }
            l.service = NWListener.Service(name: "San-\(UInt16.random(in: 1000...9999))", type: Self.service)
            l.newConnectionHandler = { [weak self] c in self?.attempt(c) }
            l.stateUpdateHandler = { [weak self] s in
                switch s {
                case .waiting(let e): self?.report(e)
                case .failed: self?.listener?.cancel(); self?.listener = nil   // `tick` mở lại
                default: break
                }
            }
            listener = l
            l.start(queue: queue)
        } else {
            guard browser == nil else { return }
            let p = NWParameters()
            p.includePeerToPeer = true
            let b = NWBrowser(for: .bonjour(type: Self.service, domain: nil), using: p)
            b.browseResultsChangedHandler = { [weak self] found, _ in found.forEach { self?.dial($0.endpoint) } }
            b.stateUpdateHandler = { [weak self] s in
                switch s {
                case .waiting(let e): self?.report(e)
                case .failed: self?.browser?.cancel(); self?.browser = nil
                default: break
                }
            }
            browser = b
            b.start(queue: queue)
        }
    }

    /// -65570 (kDNSServiceErr_PolicyDenied): người dùng chưa cho phép tìm thiết bị trong mạng nội bộ.
    private func report(_ error: NWError) {
        if case .dns(let code) = error, Int(code) == -65570 { onState?(.noPermission) }
    }

    private func dial(_ endpoint: NWEndpoint) {
        guard connection == nil, !trying.contains(where: { $0.endpoint == endpoint }) else { return }
        attempt(NWConnection(to: endpoint, using: parameters()))
    }

    private func attempt(_ c: NWConnection) {
        guard !isClosed else { return c.cancel() }
        trying.append(c)
        c.stateUpdateHandler = { [weak self, weak c] s in
            guard let self, let c else { return }
            switch s {
            case .ready: accept(c)
            case .failed, .cancelled: drop(c)
            case .waiting: c.cancel()   // sai mã hoặc ngoài tầm: bỏ, lần quét sau thử lại
            default: break
            }
        }
        c.start(queue: queue)
    }

    private func accept(_ c: NWConnection) {
        // Máy phụ nối lại khi máy chính chưa kịp biết đường cũ đã đứt: lấy đường mới.
        let old = connection
        trying.removeAll { $0 === c }
        connection = c
        old?.cancel()
        buffer = Data()
        lastHeard = Self.now
        // Quét tiếp sẽ làm sóng bị ngắt quãng.
        browser?.cancel()
        browser = nil
        read(c)
        write(.hello(version: LivePacket.version))
        onState?(.connected)
    }

    private func drop(_ c: NWConnection) {
        trying.removeAll { $0 === c }
        guard connection === c else { return }
        connection = nil
        guard !isClosed else { return }
        onState?(.searching)
        open()
    }

    private func read(_ c: NWConnection) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self, weak c] data, _, done, error in
            guard let self, let c, c === connection else { return }
            let time = Self.now
            if let data, !data.isEmpty {
                lastHeard = time
                buffer.append(data)
                do {
                    for p in try LivePacket.take(from: &buffer) {
                        // Trả lời hỏi giờ ngay tại đây, qua giao diện thì trễ thất thường.
                        if case .ping(let sent) = p { write(.pong(sent: sent, remote: Self.now)) } else { onPacket?(p, time) }
                    }
                } catch { return c.cancel() }
            }
            if done || error != nil { c.cancel() } else { read(c) }
        }
    }

    private func tick() {
        guard !isClosed else { return }
        if let c = connection {
            write(.ping(sent: Self.now))
            if Self.now - lastHeard > 5 { c.cancel() }   // ra khỏi tầm sóng thì hệ thống báo rất trễ
        } else if isMain {
            open()
        } else if let browser {
            browser.browseResults.forEach { dial($0.endpoint) }
        } else { open() }
    }
}
