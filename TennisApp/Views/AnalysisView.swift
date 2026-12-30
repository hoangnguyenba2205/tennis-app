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

    private var swings: [Swing] { session.swings.filter { player == nil || $0.player == player } }

    var body: some View {
        let shots = session.shots
        // Lỗi về đường bóng chưa gắn được cho từng người, nên chỉ hiện khi xem chung.
        let findings = Report.findings(swings: swings, shots: player == nil ? shots : [])
        List {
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

            if session.players.count > 1 {
                Section("Người chơi phía gần máy") {
                    Picker("Xem của", selection: $player) {
                        Text("Tất cả").tag(UUID?.none)
                        ForEach(session.players) { Text($0.name).tag(UUID?.some($0.id)) }
                    }
                    ForEach(session.players) { p in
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

                if shots.contains(where: { $0.landing != nil }) {
                    Section("Điểm bóng nảy") {
                        CourtMap(shots: shots).frame(height: 320)
                        Text("Chấm đặc: bóng từ phía gần máy. Chấm rỗng: bóng từ phía xa.").font(.callout).foregroundStyle(.secondary)
                    }
                }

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

/// Sân nhìn từ trên xuống, phía gần máy quay ở dưới.
struct CourtMap: View {
    let shots: [Shot]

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
            for shot in shots {
                guard let p = shot.landing else { continue }
                let c = at(p.x, p.y)
                let dot = Path(ellipseIn: CGRect(x: c.x - 4, y: c.y - 4, width: 8, height: 8))
                shot.awayFromCamera == true ? context.fill(dot, with: .color(shot.color)) : context.stroke(dot, with: .color(shot.color), lineWidth: 2)
            }
        }
        .accessibilityLabel("Sơ đồ \(shots.filter { $0.landing != nil }.count) điểm bóng nảy")
    }
}
