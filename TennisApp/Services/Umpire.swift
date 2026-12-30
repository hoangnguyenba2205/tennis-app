import AVFoundation
import TennisCore
import UIKit

/// Trận app tự đếm điểm. Máy chính giữ tỉ số và quyết định; máy phụ gửi những gì nó thấy và hiện lại tỉ số.
@MainActor @Observable
final class Umpire {
    enum Role: String, CaseIterable { case solo, main, second }

    let role: Role
    private(set) var score: LiveScore?
    private(set) var linkState = PeerLink.State.searching
    /// Máy kia có thấy sân không; nil là chưa báo.
    private(set) var otherSeesCourt: Bool?
    private(set) var otherIsRecording = false
    private(set) var otherIsOld = false
    /// Sai số khớp giờ giữa hai máy, giây.
    private(set) var clockError: Double?
    private(set) var isRunning = false
    let code: String
    let recorder: RecorderModel
    var speaks: Bool

    @ObservationIgnored private var link: PeerLink?
    @ObservationIgnored private var sync = ClockSync()
    @ObservationIgnored private var mine: (strokes: [SeenStroke], hits: [Double], through: Double) = ([], [], 0)
    @ObservationIgnored private var theirs: (strokes: [SeenStroke], hits: [Double], through: Double) = ([], [], 0)
    @ObservationIgnored private var closed = 0.0
    @ObservationIgnored private var talking: ClosedRange<Double>?
    @ObservationIgnored private let voice = AVSpeechSynthesizer()
    @ObservationIgnored private let referee: Referee
    /// Gọi mỗi khi tỉ số đổi, để lưu trận.
    @ObservationIgnored var onScore: ((Match) -> Void)?

    init(role: Role, match: Match? = nil, firstEnd: CourtEnd = .home, changesEnds: Bool = true, isDoubles: Bool = false, speaks: Bool = true, code: String? = nil) {
        self.role = role
        self.speaks = speaks && role != .second
        self.code = code ?? String(format: "%04d", Int.random(in: 0...9999))
        referee = Referee(isDoubles: isDoubles)
        recorder = RecorderModel()
        recorder.tracksLive = true
        recorder.playsSound = self.speaks
        score = match.map { LiveScore(match: $0, firstEnd: firstEnd, changesEnds: changesEnds) }
    }

    var isLinked: Bool { linkState == .connected }
    /// App có đang tự đếm không, hay chỉ còn bấm tay.
    var canCall: Bool { recorder.lockedCourt != nil || isLinked && otherSeesCourt == true }
    var last: LiveScore.Entry? { score?.entries.last }

    func open() {
        recorder.engine.onStrokes = { [weak self] s, h, t in Task { @MainActor in self?.saw(s, h, t) } }
        guard role != .solo, link == nil else { return }
        let l = PeerLink(isMain: role == .main, code: code)
        l.onState = { [weak self] s in Task { @MainActor in self?.linkChanged(s) } }
        l.onPacket = { [weak self] p, t in Task { @MainActor in self?.received(p, t) } }
        link = l
        l.start()
    }

    func close() {
        // Có cuộc gọi hoặc rời app làm máy chính dừng giữa chừng: báo máy phụ dừng theo.
        if role == .main, isRunning { link?.send(.running(false)) }
        link?.close()
        link = nil
        voice.stopSpeaking(at: .immediate)
    }

    // MARK: Bắt đầu và kết thúc

    func begin() async {
        closed = PeerLink.now
        await recorder.record()
        guard recorder.state == .recording else { return }
        isRunning = true
        if role == .main { link?.send(.running(true)); broadcast() }
    }

    func end() async {
        isRunning = false
        if role == .main { link?.send(.running(false)) }
        score?.finish(at: Date())
        if role != .second, let score { onScore?(score.match) }
        await recorder.stop()
    }

    // MARK: Người chơi bấm

    func apply(_ command: LiveCommand) {
        guard role != .second else { link?.send(.command(command)); return }
        let before = score?.entries.count ?? 0
        score?.apply(command)
        changed()
        guard let score, let entry = score.entries.last else { return }
        // Pha đang dở mà người chơi đã bấm điểm thì không tính pha đó lần nữa.
        if score.entries.count > before { shut(at: max(mine.through, closed)) }
        if case .undo = command { return }
        say(score.announcement(after: entry))
    }

    // MARK: Đếm điểm

    private func saw(_ strokes: [SeenStroke], _ hits: [Double], _ through: Double) {
        mine = (strokes, hits, through)
        if role == .second {
            link?.send(.seen(strokes: strokes, hits: hits, through: through))
            link?.send(.ready(seesCourt: recorder.lockedCourt != nil, isRecording: true))
        } else { decide() }
    }

    private func decide() {
        guard isRunning, let score, score.match.state.winner == nil else { return }
        var strokes = mine.strokes, hits = mine.hits, through = mine.through
        // Máy kia chậm quá 2,5 giây thì không chờ nữa.
        var isPair = false
        let blind = recorder.lockedCourt == nil   // máy này không thấy sân thì chỉ dựa vào máy kia
        if isLinked, let offset = sync.offset, theirs.through > 0, blind || theirs.through - offset > mine.through - 2.5 {
            strokes = StrokeMerger.merge(strokes, theirs.strokes.map { $0.flipped().shifted(by: -offset) })
            hits = (hits + theirs.hits.map { $0 - offset }).sorted()
            through = blind ? theirs.through - offset : min(through, theirs.through - offset)
            isPair = !blind
        }
        if let t = talking { hits.removeAll { t.contains($0) } }
        guard let call = referee.call(strokes.filter { $0.start > closed }, hits: hits.filter { $0 > closed }, server: score.serverEnd, through: through, isPair: isPair) else { return }
        shut(at: call.end + 0.3)
        guard let entry = self.score?.add(call) else { return }
        changed()
        if let now = self.score { say(now.announcement(after: entry)) }
    }

    private func shut(at time: Double) {
        closed = max(closed, time)
        recorder.engine.close(before: closed)
        broadcast()
    }

    private func changed() {
        broadcast()
        if let score { onScore?(score.match) }
    }

    private func broadcast() {
        guard role == .main, let score else { return }
        link?.send(.score(score, closed: closed))
    }

    // MARK: Máy kia

    private func linkChanged(_ s: PeerLink.State) {
        linkState = s
        if s == .connected {
            sync = ClockSync()
            theirs = ([], [], 0)
            if role == .main { link?.send(.running(isRunning)); broadcast() }
            report()
        } else { otherSeesCourt = nil; otherIsRecording = false; clockError = nil }
    }

    /// Máy phụ báo mình đã thấy sân chưa.
    func report() {
        guard role == .second else { return }
        link?.send(.ready(seesCourt: recorder.state == .recording ? recorder.lockedCourt != nil : recorder.advice.isGood, isRecording: recorder.state == .recording))
    }

    private func received(_ p: LivePacket, _ time: Double) {
        switch p {
        case .hello(let v): otherIsOld = v != LivePacket.version
        case .ping: break
        case .pong(let sent, let remote):
            sync.add(sent: sent, remote: remote, received: time)
            clockError = sync.error
        case .seen(let strokes, let hits, let through):
            theirs = (strokes, hits, through)
            if role == .main { decide() }
        case .ready(let sees, let recording):
            otherSeesCourt = sees
            otherIsRecording = recording
            // Máy phụ mở máy quay chậm nên lỡ mất lệnh bắt đầu: nhắc lại.
            if role == .main, recording != isRunning { link?.send(.running(isRunning)) }
        case .command(let c): if role == .main { apply(c) }
        case .score(let s, let until):
            guard role == .second else { return }
            score = s
            if let offset = sync.offset { recorder.engine.close(before: until + offset) }
        case .running(let on):
            guard role == .second else { return }
            if on, recorder.state == .ready { Task { await begin() } }
            if !on, recorder.state == .recording { Task { await end() } }
        }
    }

    // MARK: Đọc tỉ số

    private func say(_ text: String) {
        guard speaks, !text.isEmpty else { return }
        voice.stopSpeaking(at: .immediate)
        let u = AVSpeechUtterance(string: text)
        u.voice = AVSpeechSynthesisVoice(language: AppLanguage.current == .vi ? "vi-VN" : "en-US")
        voice.speak(u)
        // Micro nghe cả tiếng app đọc: bỏ qua các "tiếng bóng" trong lúc đó.
        let now = PeerLink.now
        talking = now...(now + 1 + Double(text.count) * 0.09)
    }

    #if DEBUG
    /// Màn mẫu để chụp trên máy ảo.
    static func sample(_ role: Role, sure: Bool, isLinked: Bool = true) -> Umpire {
        var m = Match(names: ["Mình", "Đối thủ"], rules: .init(setsToWin: 1))
        m.startedAt = Date().addingTimeInterval(-1500)
        let u = Umpire(role: role, match: m, speaks: false, code: "4821")
        for _ in 0..<4 { u.score?.add(.point(.a)) }
        for s in [Side.b, .a, .a] { u.score?.add(.point(s)) }
        u.score?.add(Call(verdict: .point(.home), reason: .out, isSure: sure, start: 0, end: 3, strokes: 5, server: .away, margin: sure ? 0.8 : 0.1))
        u.linkState = isLinked ? .connected : .searching
        u.otherSeesCourt = true
        u.otherIsRecording = true
        return u
    }

    /// Nối hai đầu ngay trong một máy ảo, rồi thử một đầu sai mã.
    static func linkTest() async -> String {
        final class Box: @unchecked Sendable { var log: [String] = [], sync = ClockSync(), states: [String] = []; let lock = NSLock()
            func with(_ f: (Box) -> Void) { lock.lock(); f(self); lock.unlock() } }
        let a = Box(), b = Box(), w = Box()
        let main = PeerLink(isMain: true, code: "4821"), second = PeerLink(isMain: false, code: "4821"), wrong = PeerLink(isMain: false, code: "1111")
        let start = PeerLink.now
        for (l, box) in [(main, a), (second, b), (wrong, w)] {
            l.onState = { s in box.with { $0.states.append(String(format: "%.1f ", PeerLink.now - start) + "\(s)") } }
            l.onPacket = { p, t in box.with {
                if case .pong(let sent, let remote) = p { $0.sync.add(sent: sent, remote: remote, received: t) }
                if case .score(let s, _) = p { $0.log.append("ti so \(s.match.state.points)") }
                if case .command(let c) = p { $0.log.append("lenh \(c)") }
            } }
        }
        wrong.start(); main.start()
        try? await Task.sleep(for: .seconds(5))
        second.start()
        try? await Task.sleep(for: .seconds(8))
        var score = LiveScore(match: Match()); score.add(.point(.a))
        main.send(.score(score, closed: 1)); second.send(.command(.fault))
        try? await Task.sleep(for: .seconds(1))
        // Đứt giữa chừng rồi vào lại.
        second.close()
        let again = PeerLink(isMain: false, code: "4821")
        again.onState = { s in b.with { $0.states.append(String(format: "lai %.1f ", PeerLink.now - start) + "\(s)") } }
        again.start()
        try? await Task.sleep(for: .seconds(8))
        again.close(); main.close(); wrong.close()
        return "NOI chinh \(a.states) \(a.log) | phu \(b.states) \(b.log) lech \(b.sync.offset ?? 99) sai so \(b.sync.error ?? 99) | sai ma \(w.states)"
    }
    #endif
}
