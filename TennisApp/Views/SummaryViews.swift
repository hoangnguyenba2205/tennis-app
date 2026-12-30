import Charts
import SwiftUI
import TennisCore

struct SummaryCard: View {
    let title: String
    let subtitle: String
    let rows: [(String, String)]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.title3.bold())
                Text(subtitle).font(.callout).opacity(0.8)
            }
            LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], spacing: 14) {
                ForEach(rows, id: \.0) { row in
                    VStack(alignment: .leading) {
                        Text(row.1).font(.title2.bold().monospacedDigit())
                        Text(row.0).font(.callout).opacity(0.8)
                    }
                }
            }
        }
        .foregroundStyle(.white).padding(20).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(red: 0.06, green: 0.33, blue: 0.27), in: .rect(cornerRadius: 16))
    }
}

/// Thẻ kèm nút gửi ảnh.
struct ShareableCard: View {
    let card: SummaryCard
    var body: some View {
        VStack {
            card
            if let image = render() {
                ShareLink(item: Image(uiImage: image), preview: SharePreview(card.title, image: Image(uiImage: image))) {
                    Label("Gửi thẻ này", systemImage: "square.and.arrow.up")
                }.padding(.top, 8)
            }
        }
    }
    private func render() -> UIImage? {
        let renderer = ImageRenderer(content: card.frame(width: 380).padding(12))
        renderer.scale = 3
        return renderer.uiImage
    }
}

struct SessionSummary: View {
    let session: Session
    var body: some View {
        let counted = session.counted, s = session.stats(counted)
        var rows = [("Cả buổi", session.duration.clock), ("Bóng sống", s.playTime.clock), ("Số pha bóng", "\(s.rallyCount)"),
                    ("Pha dài nhất", "\(s.longestRally) tiếng bóng")]
        if session.analyzedCount > 0 {
            // Ở phía xa thì không nhận được quả giao, đừng ghi 0.
            if counted.near > 0 {
                let title = !counted.isKnown ? "Quả giao phía gần máy" : counted.far > 0 ? tr("Quả giao lúc bạn ở gần máy", "Your serves, near side") : tr("Quả giao bên bạn", "Your serves")
                rows.append((title, "\(s.serveCount)"))
            }
            if let v = s.topSpeed { rows.append(("Nhanh nhất (ước lượng)", "~\(Int(v / 5) * 5) km/h")) }
        }
        return ScrollView {
            ShareableCard(card: SummaryCard(title: session.title, subtitle: "Tổng kết buổi tập", rows: rows)).padding()
            if session.analyzedCount > 0 {
                VStack(alignment: .leading, spacing: 6) { CountedNote(counted: counted) }.font(.callout).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal).padding(.bottom, 8)
            }
            if let seconds = session.workSeconds, session.needsWork != true {
                Text(tr("Máy xử lý buổi này mất \(seconds.clock).", "Processing took \(seconds.clock).")).font(.callout).foregroundStyle(.secondary)
            }
            if session.analyzedCount == 0 {
                Text("Số quả giao có sau khi bấm Phân tích.").font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}

struct TrendsView: View {
    @Environment(Store.self) private var store

    private struct Metric: Identifiable {
        let id: String
        let note: String
        /// Số liệu của riêng người dùng, không phải của cả hai bên.
        var isPersonal = true
        let value: (SessionStats) -> Double?
    }

    private let metrics = [
        Metric(id: "Số tiếng bóng trung bình mỗi pha", note: "Càng cao là đánh càng bền", isPersonal: false) { $0.rallyCount > 0 ? $0.averageHits : nil },
        Metric(id: "Tỉ lệ cú có lỗi tư thế (%)", note: "Càng thấp càng tốt") { $0.issueRate.map { $0 * 100 } },
        Metric(id: "Tỉ lệ bóng rơi ngắn (%)", note: "Càng thấp càng tốt") { $0.shortRate.map { $0 * 100 } },
    ]

    private typealias Entry = (date: Date, stats: SessionStats, isKnown: Bool, unsure: Int)

    private func points() -> [Entry] {
        store.sessions.filter { $0.detectionDone && $0.isSample != true }.sorted { $0.date < $1.date }.map { s in let c = s.counted; return (date: s.date, stats: s.stats(c), isKnown: c.isKnown, unsure: c.unsure.count) }
    }

    #if DEBUG
    /// Máy ảo không nhận được tư thế nên vẽ thử bằng số giả.
    private static let sample: [Entry] = (0..<4).map { i in
        var s = SessionStats(rallies: [], swings: [], shots: [])
        s.rallyCount = 10; s.averageHits = 4 + Double(i) * 0.6; s.issueRate = 0.5 - Double(i) * 0.08; s.shortRate = 0.4 - Double(i) * 0.05
        return (Date().addingTimeInterval(Double(i - 4) * 604800), s, i > 1, i == 3 ? 2 : 0)
    }
    #endif

    var body: some View {
        // Tính một lần cho mỗi buổi rồi dùng cho mọi biểu đồ.
        #if DEBUG
        let data = Demo.tab == "trends" ? Self.sample : points()
        #else
        let data = points()
        #endif
        NavigationStack {
            List {
                ForEach(metrics) { m in
                    let points = data.compactMap { d in m.value(d.stats).map { (date: d.date, value: $0, isKnown: d.isKnown || !m.isPersonal, unsure: m.isPersonal ? d.unsure : 0) } }
                    Section {
                        if points.count < 2 {
                            Text("Cần ít nhất 2 buổi có số liệu này.").foregroundStyle(.secondary)
                        } else {
                            Chart(points, id: \.date) { p in
                                LineMark(x: .value("Ngày", p.date), y: .value(m.id, p.value))
                                PointMark(x: .value("Ngày", p.date), y: .value(m.id, p.value)).symbol { Circle().strokeBorder(.tint, lineWidth: p.isKnown ? 5 : 2).frame(width: 10, height: 10) }
                            }.frame(height: 160)
                        }
                    } header: { Text(m.id) } footer: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(m.note)
                            if points.contains(where: { !$0.isKnown }) {
                                Text(tr("Chấm rỗng: buổi chưa chọn \"Bạn ở đâu?\", đang tính người ở phía gần máy.", "Hollow: sessions where you have not picked your side; the near side is counted."))
                            }
                            if points.contains(where: { $0.unsure > 0 }) {
                                Text(tr("\(points.map(\.unsure).reduce(0, +)) pha chưa chắc bạn ở phía nào nên chưa tính.", "\(points.map(\.unsure).reduce(0, +)) rallies left out because your side is not certain."))
                            }
                        }.font(.callout)
                    }
                }
            }
            .navigationTitle("Tiến bộ")
        }
    }
}
