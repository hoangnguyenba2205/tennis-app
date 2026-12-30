import SwiftUI
import TennisCore

struct AnalysisView: View {
    @Environment(Store.self) private var store
    let session: Session
    let model: PlayerModel
    let busy: Bool
    let calibrate: () -> Void
    let analyze: () -> Void
    @State private var player: UUID?

    var body: some View {
        let counted = session.counted
        let swings = counted.swings.filter { player == nil || $0.player == player }
        let ids = Set(counted.swings.compactMap(\.player)), people = session.players.filter { ids.contains($0.id) || $0.id == player }
        // Lỗi về đường bóng chưa gắn được cho từng người, nên chỉ hiện khi xem chung.
        let findings = Report.findings(swings: swings, shots: player == nil ? counted.shots : [])
        List {
            #if DEBUG
            if Demo.tab == "map" { map }
            #endif
            Section {
                Button(session.calibration == nil ? "Đánh dấu 4 góc sân" : "Sửa 4 góc sân", systemImage: "viewfinder", action: calibrate)
                    .disabled(busy || !session.hasVideo)
                Picker("Tay thuận", selection: Binding(get: { session.rightHanded }, set: { v in
                    store.update(session.id) { $0.rightHanded = v; $0.analysis = [:]; $0.players = [] }
                })) {
                    Text("Phải").tag(true)
                    Text("Trái").tag(false)
                }.disabled(busy)
                if session.analyzedCount < session.rallies.count {
                    Button("Phân tích \(session.rallies.count - session.analyzedCount) pha", systemImage: "wand.and.stars", action: analyze)
                        .disabled(busy || !session.hasVideo)
                }
            } footer: {
                if session.calibration == nil {
                    Text("Chưa đánh dấu sân thì vẫn vẽ được đường bóng, nhưng không có độ cao, độ sâu, tốc độ và kiểu xoáy.").font(.callout)
                }
            }

            if people.count > 1 {
                Section(counted.isKnown ? tr("Người chơi bên bạn", "Players on your side") : "Người chơi phía gần máy") {
                    Picker("Xem của", selection: $player) {
                        Text("Tất cả").tag(UUID?.none)
                        ForEach(people) { Text($0.name).tag(UUID?.some($0.id)) }
                    }
                    ForEach(people) { p in
                        HStack {
                            Circle().fill(Color(red: p.shirt[0], green: p.shirt[1], blue: p.shirt[2])).frame(width: 18, height: 18)
                            NameField(name: p.name) { new in
                                store.update(session.id) { s in
                                    if let i = s.players.firstIndex(where: { $0.id == p.id }) { s.players[i].name = new }
                                }
                            }
                        }
                    }
                }
            }

            if session.analyzedCount > 0 {
                Section {
                    VStack(alignment: .leading, spacing: 6) { CountedNote(counted: counted) }.font(.callout)
                    if let first = counted.unsure.first {
                        Button(tr("Xem pha chưa chắc", "Go to an uncertain rally")) { model.seek(first.start + 0.05); model.pause() }.frame(minHeight: 44)
                    }
                } header: { Text(tr("Đang tính cú của ai", "Whose shots are counted")) }

                Section {
                    if findings.isEmpty { Text("Chưa thấy lỗi nào lặp lại đủ nhiều để kết luận.").foregroundStyle(.secondary) }
                    ForEach(findings) { f in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(f.title).font(.headline)
                            Text("\(f.count) trên \(f.total) cú").font(.callout).foregroundStyle(.secondary)
                            Text(f.advice).font(.callout)
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack { ForEach(f.times, id: \.self) { t in
                                    Button(t.clock) { model.seek(t); model.pause() }.buttonStyle(.bordered).font(.callout.monospacedDigit())
                                } }
                            }
                        }
                    }
                } header: { Text("Lỗi lặp lại") } footer: {
                    Text("Đây là gợi ý theo luật cố định trên tư thế, chưa thay được mắt HLV. Bấm mốc thời gian để tự xem lại.").font(.callout)
                }

                map

                Section("Các cú đánh (\(swings.count))") {
                    ForEach(StrokeKind.allCases, id: \.self) { kind in
                        let n = swings.filter { $0.kind == kind }.count
                        if n > 0 { LabeledContent(kind.title, value: "\(n)") }
                    }
                    ForEach(swings, id: \.time) { swing in swingRow(swing) }
                }
            }
        }
        .listStyle(.insetGrouped)
    }

    @ViewBuilder private var map: some View {
        let sides = session.teamSides, isKnown = !sides.isEmpty
        let spots = session.sure.flatMap { r in (session.analysis[r.id]?.shots ?? []).compactMap { CourtMap.Spot($0, sides[r.id]?.isNear) } }
        if !spots.isEmpty {
            Section("Điểm bóng nảy") {
                CourtMap(spots: spots).frame(height: 320)
                VStack(alignment: .leading, spacing: 4) {
                    ForEach([Team.mine, .other], id: \.self) { team in
                        HStack(spacing: 8) {
                            Circle().strokeBorder(team.onPaper, lineWidth: team == .mine ? 6 : 2).frame(width: 12, height: 12)
                            Text(isKnown ? (team == .mine ? tr("Bóng bên bạn đánh", "Your shots") : tr("Bóng đối thủ đánh", "Opponent's shots"))
                                 : (team == .mine ? tr("Bóng từ phía gần máy", "Shots from the near side") : tr("Bóng từ phía bên kia", "Shots from the far side")))
                        }
                    }
                    Text(isKnown ? tr("Bên bạn luôn vẽ ở nửa dưới, kể cả sau khi đổi sân.", "Your side is always drawn at the bottom, even after changing ends.")
                         : tr("Bấm Bạn ở đâu? dưới video để tô màu theo người.", "Tap Which is you? under the video to color by player.")).foregroundStyle(.secondary)
                }.font(.callout)
            }
        }
    }

    private func swingRow(_ swing: Swing) -> some View {
        HStack {
            Button { model.seek(swing.time); model.pause() } label: {
                VStack(alignment: .leading) {
                    Text("\(swing.time.clock)  \(swing.title)")
                    if !swing.issues.isEmpty { Text(swing.issues.map(\.title).joined(separator: ", ")).font(.callout).foregroundStyle(.orange) }
                }
            }.tint(.primary)
            Spacer()
            Menu {
                Section("Loại cú") {
                    ForEach(StrokeKind.allCases, id: \.self) { kind in Button(kind.title) { change(swing) { $0.set(kind, nil) } } }
                }
                if session.players.count > 1 {
                    Section("Người đánh") {
                        ForEach(session.players) { p in Button(p.name) { change(swing) { $0.player = p.id } } }
                    }
                }
            } label: { Text(session.players.first { $0.id == swing.player }?.name ?? "Sửa").font(.callout) }
        }
        .buttonStyle(.borderless)
    }

    private func change(_ swing: Swing, _ edit: (inout Swing) -> Void) {
        store.update(session.id) { s in
            for key in s.analysis.keys {
                if let i = s.analysis[key]?.swings.firstIndex(where: { $0.time == swing.time }) { edit(&s.analysis[key]!.swings[i]) }
            }
        }
    }
}

private struct NameField: View {
    @State var name: String
    let save: (String) -> Void
    var body: some View { TextField("Tên", text: $name).onSubmit { save(name) } }
}

/// Sân nhìn từ trên xuống. Bên người dùng ở dưới; chưa biết thì phía gần máy ở dưới.
struct CourtMap: View {
    struct Spot {
        let point: Point2, team: Team
        init?(_ shot: Shot, _ nearIsMine: Bool?) {
            guard let p = shot.landing else { return nil }
            point = nearIsMine == false ? Point2(-p.x, Court.length - p.y) : p
            team = Team(shot, nearIsMine)
        }
    }
    let spots: [Spot]

    var body: some View {
        Canvas { context, size in
            let margin = 2.0
            let scale = min(size.width / (Court.doublesHalf * 2 + margin * 2), size.height / (Court.length + margin * 2))
            func at(_ x: Double, _ y: Double) -> CGPoint {
                CGPoint(x: size.width / 2 + x * scale, y: size.height / 2 - (y - Court.netY) * scale)
            }
            func line(_ a: CGPoint, _ b: CGPoint, _ width: Double = 1) {
                var p = Path(); p.move(to: a); p.addLine(to: b)
                context.stroke(p, with: .color(.secondary), lineWidth: width)
            }
            let s = Court.singlesHalf, d = Court.doublesHalf, service = Court.serviceFromNet
            for x in [-d, -s, s, d] { line(at(x, 0), at(x, Court.length)) }
            for y in [0, Court.length] { line(at(-d, y), at(d, y)) }
            for y in [Court.netY - service, Court.netY + service] { line(at(-s, y), at(s, y)) }
            line(at(0, Court.netY - service), at(0, Court.netY + service))
            line(at(-d - 0.9, Court.netY), at(d + 0.9, Court.netY), 3)
            for spot in spots {
                let c = at(spot.point.x, spot.point.y)
                let dot = Path(ellipseIn: CGRect(x: c.x - 4, y: c.y - 4, width: 8, height: 8))
                spot.team == .mine ? context.fill(dot, with: .color(spot.team.onPaper)) : context.stroke(dot, with: .color(spot.team.onPaper), lineWidth: 2)
            }
        }
        .accessibilityLabel("Sơ đồ \(spots.count) điểm bóng nảy")
    }
}
