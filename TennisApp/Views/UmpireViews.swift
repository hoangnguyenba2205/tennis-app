import SwiftUI
import TennisCore

/// Bảng điểm lúc đang đánh, giống nhau trên cả hai máy. Nút nào dùng ngoài sân cũng cao từ 60 pt.
struct UmpireBoard: View {
    let umpire: Umpire
    let seconds: Double
    let warnings: [String]
    let stop: () -> Void
    private static let amber = Color(red: 1.0, green: 0.72, blue: 0.20), good = Color(red: 0.30, green: 0.85, blue: 0.45)

    var body: some View {
        VStack(spacing: 8) {
            header
            if let score = umpire.score {
                HStack(spacing: 8) {
                    ForEach(Side.allCases, id: \.self) { panel($0, score) }
                }
                lastCall(score)
            } else {
                Text(tr("Đang chờ tỉ số từ máy chính", "Waiting for the main phone")).font(.title2.bold()).frame(maxHeight: .infinity)
            }
            footer
        }
        .padding(.vertical, 8)
    }

    private var header: some View {
        HStack(spacing: 10) {
            Circle().fill(.red).frame(width: 14, height: 14)
            Text(tr("Đang quay \(seconds.clock)", "Recording \(seconds.clock)")).font(.body.bold().monospacedDigit())
            Spacer()
            Text(notice.text).font(.body.bold()).foregroundStyle(notice.isGood ? Self.good : Self.amber).lineLimit(1).minimumScaleFactor(0.7)
        }
    }

    private var notice: (text: String, isGood: Bool) {
        if let w = warnings.first { return (w, false) }
        if !umpire.canCall { return (tr("Không thấy sân: chỉ bấm tay", "Court not found: tap to score"), false) }
        if umpire.role == .solo { return (tr("Một máy đang đếm", "One phone scoring"), true) }
        if !umpire.isLinked { return (tr("Mất nối, đang tự nối lại. Video vẫn quay", "Link lost, reconnecting. Still recording"), false) }
        if umpire.role == .main, !umpire.otherIsRecording { return (tr("Máy phụ chưa quay", "Second phone is not recording"), false) }
        if umpire.role == .main, umpire.otherSeesCourt == false { return (tr("Máy phụ không thấy sân", "Second phone cannot see the court"), false) }
        return (tr("Hai máy đang đếm", "Two phones scoring"), true)
    }

    private func panel(_ side: Side, _ score: LiveScore) -> some View {
        let s = score.match.state
        return Button { umpire.apply(.point(side)) } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(score.match.names[side.rawValue]).font(.title2.bold()).lineLimit(1)
                    Text(tr("Game \(s.games[side.rawValue])", "Games \(s.games[side.rawValue])")).font(.title3.bold().monospacedDigit())
                    if s.server == side { Text(s.secondServe ? tr("Giao quả hai", "Second serve") : tr("Đang giao", "Serving")).font(.body) }
                }
                Spacer(minLength: 4)
                Text(s.winner == side ? tr("Thắng", "Won") : s.pointText(side)).font(.system(size: 92, weight: .bold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.4)
            }
            .padding(.horizontal, 18).frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(side == .a ? Color(red: 0.06, green: 0.33, blue: 0.27) : Color(red: 0.15, green: 0.25, blue: 0.45), in: .rect(cornerRadius: 16))
        }
        .accessibilityHint(tr("Cộng điểm cho bên này", "Adds a point for this side"))
    }

    @ViewBuilder private func lastCall(_ score: LiveScore) -> some View {
        if let e = umpire.last {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(e.isConfirmed ? tr("Pha vừa rồi", "Last rally") : tr("Chưa chắc, bấm để chốt", "Not sure, tap to settle"))
                        .font(.body.bold()).foregroundStyle(e.isConfirmed ? .white : Self.amber)
                    Text(Self.reason(e, score)).font(.body).lineLimit(2).minimumScaleFactor(0.8)
                }
                Spacer(minLength: 0)
                ForEach(choices(e, score), id: \.title) { c in
                    Button { umpire.apply(.fix(e.id, to: c.event)) } label: {
                        Text(c.title).font(.body.bold()).lineLimit(2).minimumScaleFactor(0.8).multilineTextAlignment(.center)
                            .padding(.horizontal, 12).frame(minWidth: 76, minHeight: 60)
                            .foregroundStyle(c.isCurrent ? .black : .white)
                            .background(c.isCurrent ? Self.amber : Color(white: 0.25), in: .rect(cornerRadius: 12))
                    }
                }
            }
        } else {
            Text(tr("App tự cộng điểm sau mỗi pha. Muốn tự cộng thì chạm vào tên.", "Points are added after each rally. Tap a side to add one yourself."))
                .font(.body).frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
        }
    }

    private struct Choice { var title: String; var event: Match.Event?; var isCurrent = false }

    /// Các cách sửa pha vừa rồi. Cách app đang tạm tính nằm đầu, tô màu, để bấm một cái là chốt.
    private func choices(_ e: LiveScore.Entry, _ score: LiveScore) -> [Choice] {
        var all = Side.allCases.map { Choice(title: tr("Điểm \(score.match.names[$0.rawValue])", "\(score.match.names[$0.rawValue])"), event: .point($0)) }
        if (e.call?.strokes ?? 1) <= 2 { all.append(Choice(title: tr("Giao hỏng", "Fault"), event: .fault)) }
        let now = all.filter { $0.event == e.event }.map { Choice(title: tr("Đúng", "Correct"), event: $0.event, isCurrent: true) }
        let rest = all.filter { $0.event != e.event }
        return (e.isConfirmed ? [] : now) + rest + (e.event == nil ? [] : [Choice(title: tr("Đánh lại", "Replay"), event: nil)])
    }

    static func reason(_ e: LiveScore.Entry, _ score: LiveScore) -> String {
        let who: String
        switch e.event {
        case .point(let s): who = tr("Điểm cho \(score.match.names[s.rawValue])", "Point to \(score.match.names[s.rawValue])")
        case .fault: who = tr("Giao hỏng", "Fault")
        case nil: who = tr("Đánh lại, không tính", "Replayed, not counted")
        }
        guard let c = e.call else { return who }
        let far = c.margin.map { abs($0) < 5 ? tr(", ước tính cách vạch \(abs($0).formatted(.number.precision(.fractionLength(1)).locale(AppLanguage.current.locale))) m", ", about \(abs($0).formatted(.number.precision(.fractionLength(1)).locale(AppLanguage.current.locale))) m") : "" } ?? ""
        switch c.reason {
        case .out, .serveOut: return who + tr(". Bóng ra ngoài", ". Ball out") + far
        case .net, .serveNet: return who + tr(". Bóng chạm lưới", ". Into the net")
        case .ace: return who + tr(". Giao bóng ăn điểm", ". Ace")
        case .unreturned: return who + tr(". Bóng trong sân, không trả được", ". In, not returned")
        case .unclear: return who + tr(". Không thấy rõ cú cuối", ". Last shot not seen clearly")
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            action(tr("Hoàn tác", "Undo"), .undo).disabled(umpire.score?.entries.isEmpty ?? true)
            action(umpire.score?.match.state.secondServe == true ? tr("Lỗi kép", "Double fault") : tr("Giao lỗi", "Fault"), .fault)
            action(tr("Đổi bên sân", "Swap ends"), .swapEnds)
            Spacer(minLength: 0)
            HoldButton(title: umpire.role == .second ? tr("Giữ 1 giây để dừng máy này", "Hold 1 s to stop this phone") : tr("Giữ 1 giây để kết thúc", "Hold 1 s to finish"), height: 60, action: stop)
        }
    }

    private func action(_ title: String, _ c: LiveCommand) -> some View {
        Button { umpire.apply(c) } label: {
            Text(title).font(.body.bold()).lineLimit(1).minimumScaleFactor(0.8).padding(.horizontal, 14).frame(minHeight: 60).background(Color(white: 0.2), in: .rect(cornerRadius: 12))
        }
    }
}

/// Dòng trạng thái nối máy ở màn canh khung.
struct LinkStatus: View {
    let umpire: Umpire
    var body: some View {
        if umpire.role != .solo {
            VStack(alignment: .leading, spacing: 2) {
                if umpire.role == .main, !umpire.isLinked {
                    Text(tr("Mã nối máy phụ", "Code for second phone")).font(.body)
                    Text(umpire.code).font(.system(size: 40, weight: .bold)).monospacedDigit().accessibilityLabel(umpire.code.map(String.init).joined(separator: " "))
                }
                Text(text).font(.body.bold()).foregroundStyle(isGood ? Color(red: 0.30, green: 0.85, blue: 0.45) : Color(red: 1.0, green: 0.72, blue: 0.20))
            }
        }
    }
    private var isGood: Bool { umpire.isLinked && !umpire.otherIsOld && (umpire.role == .second || umpire.otherSeesCourt == true) }
    private var text: String {
        switch umpire.linkState {
        case .noPermission: return tr("Vào Cài đặt, mục Tennis, bật Mạng cục bộ", "Turn on Local Network in Settings, Tennis")
        case .searching: return umpire.role == .main ? tr("Đang chờ máy phụ", "Waiting for second phone") : tr("Đang tìm máy chính có mã \(umpire.code)", "Looking for main phone \(umpire.code)")
        case .connected:
            if umpire.otherIsOld { return tr("Hai máy khác bản app, hãy cài cùng bản", "App versions differ") }
            if umpire.role == .second { return tr("Đã nối. Máy chính bấm là máy này tự quay", "Linked. Starts with the main phone") }
            return umpire.otherSeesCourt == true ? tr("Máy phụ đã nối và thấy sân", "Second phone linked, court found") : tr("Máy phụ đã nối, chưa thấy đúng khung", "Second phone linked, framing not ready")
        }
    }
}

/// Máy phụ nhập mã đang hiện trên máy chính.
struct JoinView: View {
    @Environment(\.dismiss) private var dismiss
    let join: (String) -> Void
    @State private var code = ""
    @FocusState private var isTyping: Bool

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 18) {
                Text(tr("Đặt máy này ở đầu sân đối diện máy chính, rồi nhập mã 4 số đang hiện trên máy chính.",
                        "Place this phone at the other end of the court, then enter the 4-digit code shown on the main phone.")).font(.body)
                TextField("0000", text: $code).keyboardType(.numberPad).focused($isTyping)
                    .font(.system(size: 64, weight: .bold)).monospacedDigit().multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, minHeight: 90).background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 14))
                    .accessibilityLabel(tr("Mã 4 số", "4-digit code"))
                    .onChange(of: code) { _, new in code = String(new.filter(\.isNumber).prefix(4)) }
                Button { dismiss(); join(code) } label: { Text(tr("Nối máy", "Connect")).font(.headline).frame(maxWidth: .infinity, minHeight: 50) }
                    .buttonStyle(.borderedProminent).disabled(code.count != 4)
                Text(tr("Bật Wi-Fi và Bluetooth ở cả hai máy, không cần internet. Nối thẳng có thể chập chờn khi hai máy cách hơn 20-30 m; khi đó bật Điểm truy cập cá nhân ở một máy rồi cho máy kia vào.",
                        "Turn on Wi-Fi and Bluetooth on both phones; no internet needed. A direct link can be unstable beyond 20-30 m. If so, turn on Personal Hotspot on one phone and join it from the other."))
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
            }
            .padding()
            .navigationTitle(tr("Làm máy phụ", "Second phone")).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(tr("Huỷ", "Cancel")) { dismiss() } } }
            .onAppear { isTyping = true }
        }
    }
}
