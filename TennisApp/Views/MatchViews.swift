import SwiftUI
import TennisCore

struct MatchesView: View {
    @Environment(Store.self) private var store
    @State private var showsNew = false
    @State private var path: [UUID] = []
    @Environment(WorkQueue.self) private var work
    @State private var umpire: Umpire?
    @State private var showsJoin = false

    var body: some View {
        NavigationStack(path: $path) {
            List {
                ForEach(store.matches) { m in
                    NavigationLink(value: m.id) {
                        VStack(alignment: .leading) {
                            Text(m.names.joined(separator: " - ")).font(.headline)
                            Text(m.scoreLine).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                }
                .onDelete { offsets in offsets.map { store.matches[$0] }.forEach(store.delete) }
            }
            .overlay {
                if store.matches.isEmpty {
                    ContentUnavailableView("Chưa có trận nào", systemImage: "tennis.racket", description: Text("Bấm Trận mới để bắt đầu tính điểm."))
                }
            }
            .navigationTitle("Tính điểm")
            .navigationDestination(for: UUID.self) { ScoreView(id: $0) }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button(tr("Làm máy phụ", "Second phone")) { showsJoin = true } }
                ToolbarItem(placement: .topBarTrailing) { Button("Trận mới") { showsNew = true } }
            }
            .sheet(isPresented: $showsJoin) { JoinView { open(Umpire(role: .second, code: $0)) } }
            .fullScreenCover(isPresented: Binding(get: { umpire != nil }, set: { if !$0 { umpire = nil } })) {
                if let umpire {
                    RecordView(onSaved: { s in
                        store.add(s)
                        work.add(s.id)
                        if let id = umpire.score?.match.id, store.match(id) != nil { path = [id] }
                    }, umpire: umpire)
                }
            }
            #if DEBUG
            .onAppear {
                switch Demo.tab {
                case "newmatch": UserDefaults.standard.set("main", forKey: "scoring"); showsNew = true
                case "join": showsJoin = true
                default: break
                }
            }
            .fullScreenCover(isPresented: .constant(Demo.tab.hasPrefix("ump"))) {
                RecordView(onSaved: { _ in }, umpire: .sample(Demo.tab == "ump3" ? .second : .main, sure: Demo.tab != "ump2", isLinked: Demo.tab != "ump1"), sample: Demo.tab == "ump1" ? .framing : .board)
            }
            #endif
            .sheet(isPresented: $showsNew) {
                NewMatchView { match, umpire in
                    if let umpire { open(umpire) } else { store.add(match); path = [match.id] }
                }
            }
        }
    }

    /// Chờ tờ nhập liệu đóng xong rồi mới mở màn quay, mở chồng thì iOS bỏ qua.
    private func open(_ new: Umpire) {
        new.onScore = { m in
            if store.match(m.id) == nil { store.add(m) } else { store.update(match: m.id) { $0 = m } }
        }
        Task { try? await Task.sleep(for: .seconds(0.6)); umpire = new }
    }
}

private struct NewMatchView: View {
    @Environment(\.dismiss) private var dismiss
    let start: (Match, Umpire?) -> Void
    @AppStorage("teamA") private var a = "Mình"
    @AppStorage("teamB") private var b = "Đối thủ"
    @AppStorage("setsToWin") private var setsToWin = 1
    @AppStorage("noAd") private var noAd = false
    @AppStorage("superTiebreak") private var superTiebreak = false
    @State private var first = Side.a
    @AppStorage("scoring") private var scoring = "tay"
    @AppStorage("isDoubles") private var isDoubles = false
    @AppStorage("changesEnds") private var changesEnds = true
    @AppStorage("speaks") private var speaks = true
    @State private var near = Side.a

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker(tr("Ai đếm điểm", "Who keeps score"), selection: $scoring) {
                        Text(tr("Tự bấm", "I tap")).tag("tay")
                        Text(tr("App, 1 máy", "App, 1 phone")).tag("solo")
                        Text(tr("App, 2 máy", "App, 2 phones")).tag("main")
                    }.pickerStyle(.segmented)
                } header: { Text(tr("Ai đếm điểm", "Who keeps score")) } footer: {
                    if scoring != "tay" {
                        Text(scoring == "main"
                             ? tr("Mỗi máy một đầu sân, sau vạch cuối sân. Máy này là máy chính. Bản thử: pha nào app chưa chắc sẽ hỏi lại bạn.",
                                  "One phone behind each baseline. This is the main phone. Trial feature: the app asks when it is not sure.")
                             : tr("Đặt máy sau vạch cuối sân. Một máy hay bỏ sót bóng nên sẽ hỏi lại nhiều hơn hai máy.",
                                  "Place the phone behind the baseline. One phone misses more balls, so it asks more often than two."))
                        .font(.callout)
                    }
                }
                Section("Hai bên (đánh đôi thì ghi cả hai tên)") {
                    TextField("Bên 1", text: $a)
                    TextField("Bên 2", text: $b)
                    Picker("Giao trước", selection: $first) { Text(a).tag(Side.a); Text(b).tag(Side.b) }
                }
                if scoring != "tay" {
                    Section(tr("Trên sân", "On court")) {
                        Picker(tr("Đứng phía máy này lúc đầu", "Starts at this phone's end"), selection: $near) { Text(a).tag(Side.a); Text(b).tag(Side.b) }
                        Toggle(tr("Đổi sân sau game lẻ", "Change ends after odd games"), isOn: $changesEnds)
                        Toggle(tr("Đánh đôi", "Doubles"), isOn: $isDoubles)
                        Toggle(tr("Đọc to tỉ số", "Speak the score"), isOn: $speaks)
                    }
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
                        let match = Match(names: [a, b], rules: .init(setsToWin: setsToWin, noAd: noAd, superTiebreak: superTiebreak), firstServer: first)
                        start(match, Umpire.Role(rawValue: scoring).map {
                            Umpire(role: $0, match: match, firstEnd: near == .a ? .home : .away, changesEnds: changesEnds, isDoubles: isDoubles, speaks: speaks)
                        })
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
                            Text(state.server == side ? "Đang giao" : " ").font(.callout)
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
