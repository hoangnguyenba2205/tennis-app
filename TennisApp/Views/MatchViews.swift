import SwiftUI
import TennisCore

struct MatchesView: View {
    @Environment(Store.self) private var store
    @State private var showsNew = false
    @State private var path: [UUID] = []

    var body: some View {
        NavigationStack(path: $path) {
            List {
                ForEach(store.matches) { m in
                    NavigationLink(value: m.id) {
                        VStack(alignment: .leading) {
                            Text(m.names.joined(separator: " - ")).font(.headline)
                            Text(m.scoreLine).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                }
                .onDelete { offsets in offsets.map { store.matches[$0] }.forEach(store.delete) }
            }
            .overlay {
                if store.matches.isEmpty {
                    ContentUnavailableView("Chưa có trận nào", systemImage: "sportscourt", description: Text("Bấm dấu cộng để bắt đầu tính điểm."))
                }
            }
            .navigationTitle("Tính điểm")
            .navigationDestination(for: UUID.self) { ScoreView(id: $0) }
            .toolbar { Button("Trận mới", systemImage: "plus") { showsNew = true } }
            .sheet(isPresented: $showsNew) {
                NewMatchView { match in
                    store.add(match)
                    path = [match.id]
                }
            }
        }
    }
}

private struct NewMatchView: View {
    @Environment(\.dismiss) private var dismiss
    let start: (Match) -> Void
    @AppStorage("teamA") private var a = "Mình"
    @AppStorage("teamB") private var b = "Đối thủ"
    @AppStorage("setsToWin") private var setsToWin = 1
    @AppStorage("noAd") private var noAd = false
    @AppStorage("superTiebreak") private var superTiebreak = false
    @State private var first = Side.a

    var body: some View {
        NavigationStack {
            Form {
                Section("Hai bên (đánh đôi thì ghi cả hai tên)") {
                    TextField("Bên 1", text: $a)
                    TextField("Bên 2", text: $b)
                    Picker("Giao trước", selection: $first) { Text(a).tag(Side.a); Text(b).tag(Side.b) }
                }
                Section("Luật") {
                    Picker("Số set", selection: $setsToWin) { Text("1 set").tag(1); Text("Thắng 2 trong 3").tag(2) }
                    Toggle("Không tính lợi (no-ad)", isOn: $noAd)
                    if setsToWin == 2 { Toggle("Set 3 là tie-break 10 điểm", isOn: $superTiebreak) }
                }
            }
            .navigationTitle("Trận mới").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Huỷ") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Bắt đầu") {
                        dismiss()
                        start(Match(names: [a, b], rules: .init(setsToWin: setsToWin, noAd: noAd, superTiebreak: superTiebreak), firstServer: first))
                    }
                }
            }
        }
    }
}

extension Match {
    var scoreLine: String {
        let s = state
        var parts = s.sets.map { set in "\(set.a)-\(set.b)" + (set.tiebreak.map { " (\($0.min() ?? 0))" } ?? "") }
        if s.winner == nil, endedAt == nil || s.games != [0, 0] { parts.append("\(s.games[0])-\(s.games[1])") }
        return parts.joined(separator: "  ")
    }
}

struct ScoreView: View {
    @Environment(Store.self) private var store
    let id: UUID

    var body: some View {
        if let match = store.match(id) {
            let state = match.state
            Group {
                if match.endedAt != nil { summary(match, state) } else { board(match, state) }
            }
            .navigationTitle(match.endedAt == nil ? "Đang đấu" : "Kết quả").navigationBarTitleDisplayMode(.inline)
            .onAppear { UIApplication.shared.isIdleTimerDisabled = match.endedAt == nil }
            .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        }
    }

    private func board(_ match: Match, _ state: MatchState) -> some View {
        VStack(spacing: 12) {
            Text(match.scoreLine).font(.title2.bold().monospacedDigit())
            Text(state.inTiebreak ? "Tie-break" : (state.secondServe ? "Giao quả hai" : "Giao quả một")).foregroundStyle(.secondary)
            ForEach(Side.allCases, id: \.self) { side in
                Button { store.update(match: id) { $0.point(to: side); if $0.state.winner != nil { $0.endedAt = Date() } } } label: {
                    HStack {
                        VStack(alignment: .leading) {
                            Text(match.names[side.rawValue]).font(.title2.bold())
                            Text(state.server == side ? "Đang giao" : " ").font(.subheadline)
                        }
                        Spacer()
                        Text(state.pointText(side)).font(.system(size: 72, weight: .bold)).monospacedDigit()
                    }
                    .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
                    .foregroundStyle(.white)
                    .background(side == .a ? Color(red: 0.06, green: 0.33, blue: 0.27) : Color(red: 0.15, green: 0.25, blue: 0.45), in: .rect(cornerRadius: 16))
                }
                .accessibilityHint("Cộng điểm cho bên này")
            }
            HStack {
                Button("Hoàn tác", systemImage: "arrow.uturn.backward") { store.update(match: id) { $0.undo() } }.disabled(match.events.isEmpty)
                Spacer()
                Button(state.secondServe ? "Lỗi kép" : "Giao lỗi") {
                    store.update(match: id) { $0.fault(); if $0.state.winner != nil { $0.endedAt = Date() } }
                }
                Spacer()
                Button("Kết thúc") { store.update(match: id) { $0.endedAt = Date() } }
            }.buttonStyle(.bordered).controlSize(.large)
        }.padding()
    }

    private func summary(_ match: Match, _ state: MatchState) -> some View {
        let time = (match.endedAt ?? Date()).timeIntervalSince(match.startedAt)
        return ScrollView {
            ShareableCard(card: SummaryCard(
                title: match.names.joined(separator: " - "),
                subtitle: match.scoreLine + (state.winner.map { "   \(match.names[$0.rawValue]) thắng" } ?? ""),
                rows: [("Thời gian chơi", time.clock), ("Số pha bóng", "\(state.totalPoints)"),
                       ("Quả giao \(match.names[0])", "\(state.serves[0])"), ("Quả giao \(match.names[1]) ", "\(state.serves[1])"),
                       ("Lỗi kép \(match.names[0])", "\(state.doubleFaults[0])"), ("Lỗi kép \(match.names[1]) ", "\(state.doubleFaults[1])")]
            )).padding()
            Button("Đấu tiếp hoặc sửa điểm cuối") {
                store.update(match: id) { if $0.state.winner != nil { $0.undo() }; $0.endedAt = nil }
            }
        }
    }
}
