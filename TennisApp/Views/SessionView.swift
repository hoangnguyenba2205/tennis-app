import SwiftUI
import TennisCore

struct SessionView: View {
    enum Tab: String, CaseIterable { case rallies = "Pha bóng", analysis = "Phân tích", summary = "Tóm tắt" }

    @Environment(Store.self) private var store
    @Environment(WorkQueue.self) private var queue
    @Environment(\.verticalSizeClass) private var verticalSize
    let id: UUID
    @State private var model: PlayerModel
    @State private var tab = Tab.rallies
    @State private var work: Task<Void, Never>?
    @State private var progress: (text: String, value: Double)?
    @State private var message: String?
    @State private var shared: SharedFile?
    @State private var showsCalibration = false
    @State private var showsRelink = false
    /// Pha đang chỉnh: giữ nguyên cả khi kéo mép ra ngoài pha.
    @State private var focused: UUID?
    @State private var undo: (rally: Rally, analysis: RallyAnalysis?)?

    init(session: Session) {
        id = session.id
        _model = State(initialValue: PlayerModel(url: session.videoURL))
    }

    var body: some View {
        if let session = store.session(id) {
            content(session)
                .navigationTitle(session.title)
                .navigationBarTitleDisplayMode(.inline)
                .onAppear {
                    model.rallies = session.rallies
                    #if DEBUG
                    if Demo.tab == "analysis" { tab = .analysis }
                    if Demo.tab == "summary" { tab = .summary }
                    if Demo.tab == "court" { showsCalibration = true }
                    // Video mẫu không có pha nào chưa chắc: gán thử một pha để chụp mục này.
                    if Demo.tab == "unsure" { store.update(id) { s in if !s.rallies.isEmpty { s.rallies[s.rallies.count - 1].isUnsure = true } } }
                    if !Demo.tab.isEmpty { model.seek(3.7) }
                    #endif
                    if !session.detectionDone, session.hasVideo, session.needsWork != true { queue.add(id) }
                }
                .onChange(of: model.currentIndex, initial: true) { _, i in
                    if let i, model.rallies.indices.contains(i) { focused = model.rallies[i].id }
                }
                .onChange(of: session.rallies) { _, new in model.rallies = new }
                .onDisappear {
                    model.pause()
                    work?.cancel()
                }
                .sheet(isPresented: $showsCalibration) { CalibrationView(session: session, time: model.time) }
                .sheet(item: $shared) { file in ShareSheet(url: file.url) }
                .fileImporter(isPresented: $showsRelink, allowedContentTypes: [.movie]) { relink($0) }
                .alert("Thông báo", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                } message: { Text(message ?? "") }
        }
    }

    @ViewBuilder private func content(_ session: Session) -> some View {
        let current = model.currentIndex.map { session.rallies[min($0, session.rallies.count - 1)] }
        let shots = current.flatMap { session.analysis[$0.id]?.shots } ?? []
        VStack(spacing: 0) {
            VideoPane(model: model, session: session, shots: shots)
                .aspectRatio(verticalSize == .compact ? nil : max(session.videoWidth / max(session.videoHeight, 1), 1), contentMode: .fit)
            PlayerControls(model: model, count: session.rallies.count)
            if verticalSize != .compact {
                if let current = session.rallies.first(where: { $0.id == focused }) {
                    TrimBar(model: model, rally: current, limits: session.rallies.limits(of: current.id, duration: session.duration)) { trim(session, $0) }
                        .id(current.id)
                }
                if let undo {
                    Button(tr("Hoàn tác chỗ vừa cắt", "Undo trim"), systemImage: "arrow.uturn.backward") { restore(undo) }
                        .font(.callout).frame(minHeight: 44)
                }
                if let progress {
                    HStack {
                        ProgressView(value: progress.value) { Text(progress.text).font(.caption) }
                        Button("Dừng") { work?.cancel() }
                    }.padding(.horizontal).padding(.vertical, 6)
                }
                if let now = queue.status, now.session == id {
                    HStack {
                        ProgressView(value: now.fraction) { Text("\(now.title). \(now.remainingText)").font(.caption) }
                        Button(tr("Dừng", "Stop")) { queue.cancel(id) }
                    }.padding(.horizontal).padding(.vertical, 6)
                }
                if let error = queue.errors[id] {
                    HStack {
                        Text(error).font(.footnote)
                        Button(tr("Thử lại", "Try again")) { queue.add(id) }
                    }.padding(.horizontal).padding(.vertical, 6)
                }
                if session.cutBySight == true {
                    Text(tr("Không nghe được tiếng bóng nên pha được cắt theo hình. Nên xem lại hai mép từng pha.",
                            "No ball sound was found, so rallies were cut from the picture. Check the edges of each rally."))
                        .font(.footnote).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal).padding(.vertical, 4)
                }
                if let framing = session.framing, !framing.isGood {
                    Text("\(framing.title). " + (framing.isUsable
                        ? tr("Vẫn phân tích được, số đo kém chính xác hơn.", "Analysis works, measurements are less accurate.")
                        : tr("Chưa đo được tốc độ và điểm rơi. Vào Phân tích để tự đánh dấu sân.", "Speed and landing spots are unavailable. Open Analysis to mark the court.")))
                        .font(.footnote).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal).padding(.vertical, 4)
                }
                if !session.hasVideo {
                    Button("Thiếu video, bấm để chọn lại") { showsRelink = true }.padding(8)
                }
                Picker("Mục", selection: $tab) { ForEach(Tab.allCases, id: \.self) { Text($0.rawValue) } }
                    .pickerStyle(.segmented).padding(.horizontal).padding(.vertical, 8)
                switch tab {
                case .rallies:
                    RallyList(session: session, model: model, busy: progress != nil || queue.isWorking(on: id),
                              detect: { queue.add(id, restart: true) }, export: { export(session, [$0], name: $1, toPhotos: $2) },
                              highlights: { highlights(session) })
                case .analysis:
                    AnalysisView(session: session, model: model, busy: progress != nil || queue.isWorking(on: id),
                                 calibrate: { showsCalibration = true }, analyze: { queue.add(id) })
                case .summary:
                    SessionSummary(session: session)
                }
            }
        }
    }

    private func trim(_ s: Session, _ new: Rally) {
        guard let old = s.rallies.first(where: { $0.id == new.id }), old != new else { return }
        undo = (old, s.analysis[old.id])
        // Nới ra thì có thêm hình chưa xem nên phân tích lại; thu vào thì chỉ bỏ phần nằm ngoài.
        let isWider = new.start < old.start - 0.2 || new.end > old.end + 0.2
        store.update(id) { s in
            guard let i = s.rallies.firstIndex(where: { $0.id == new.id }) else { return }
            s.rallies[i] = new
            if isWider { s.analysis[new.id] = nil } else {
                s.analysis[new.id]?.shots.removeAll { $0.start < new.start || $0.start > new.end }
                s.analysis[new.id]?.swings.removeAll { $0.time < new.start || $0.time > new.end }
            }
        }
        if isWider { queue.add(id) }
    }

    private func restore(_ old: (rally: Rally, analysis: RallyAnalysis?)) {
        store.update(id) { s in
            guard let i = s.rallies.firstIndex(where: { $0.id == old.rally.id }) else { return }
            s.rallies[i] = old.rally
            s.analysis[old.rally.id] = old.analysis
        }
        undo = nil
    }

    private func start(_ text: String, _ job: @escaping @MainActor () async throws -> Void) {
        guard progress == nil else { return }
        progress = (text, 0)
        UIApplication.shared.isIdleTimerDisabled = true
        work = Task {
            do { try await job() } catch is CancellationError {} catch { message = error.localizedDescription }
            progress = nil
            work = nil
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }

    private func report(_ value: Double) { if progress != nil { progress?.value = value } }

    private func export(_ s: Session, _ rallies: [Rally], name: String, toPhotos: Bool) {
        start("Đang xuất video") {
            let url = try await Exporter.export(s, rallies: rallies, name: name)
            if toPhotos {
                try await Exporter.saveToPhotos(url)
                message = "Đã lưu vào Ảnh."
            } else {
                shared = SharedFile(url: url)
            }
        }
    }

    private func highlights(_ s: Session) {
        var speeds: [UUID: Double] = [:]
        for (key, value) in s.analysis { speeds[key] = value.shots.compactMap(\.speed).max() }
        export(s, Highlights.pick(from: s.sure, count: 5, speeds: speeds), name: "Pha hay - \(s.title)", toPhotos: false)
    }

    private func relink(_ result: Result<URL, Error>) {
        start("Đang chép video") {
            let name = try await SessionsView.copy(result.get())
            let new = try await VideoImport.session(fileName: name)
            store.update(id) { $0.videoFile = name; $0.duration = new.duration; $0.videoWidth = new.videoWidth; $0.videoHeight = new.videoHeight }
            model.close()
            model = PlayerModel(url: Store.videoFolder.appendingPathComponent(name))
            model.rallies = store.session(id)?.rallies ?? []
        }
    }
}

struct SharedFile: Identifiable { let id = UUID(); let url: URL }

struct ShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

struct RallyList: View {
    @Environment(Store.self) private var store
    let session: Session
    let model: PlayerModel
    let busy: Bool
    let detect: () -> Void
    let export: (Rally, String, Bool) -> Void
    let highlights: () -> Void
    @State private var asksToDrop = false

    var body: some View {
        ScrollViewReader { proxy in
            List {
                if !session.unsure.isEmpty {
                    Section {
                        Text(tr("\(session.unsure.count) pha máy chưa chắc, có thể chỉ là nhặt bóng hoặc sân bên cạnh. Chưa tính vào số liệu cho tới khi bạn bấm Giữ.",
                                "\(session.unsure.count) rallies are uncertain and may be ball pickup or the next court. They are left out of the numbers until you tap Keep."))
                        Button(tr("Bỏ hết các pha chưa chắc", "Remove all uncertain rallies"), role: .destructive) { asksToDrop = true }
                            .frame(minHeight: 44).disabled(busy)
                            .confirmationDialog(tr("Bỏ \(session.unsure.count) pha chưa chắc?", "Remove \(session.unsure.count) uncertain rallies?"), isPresented: $asksToDrop, titleVisibility: .visible) {
                                Button(tr("Bỏ hết", "Remove all"), role: .destructive) {
                                    store.update(session.id) { s in
                                        for r in s.unsure { s.analysis[r.id] = nil }
                                        s.rallies.removeAll { $0.isUnsure == true }
                                    }
                                }
                            } message: { Text(tr("Video gốc vẫn còn.", "The original video is kept.")) }
                    }
                }
                Section {
                    ForEach(Array(session.rallies.enumerated()), id: \.element.id) { i, rally in
                        row(i, rally).id(rally.id)
                    }
                } header: {
                    HStack {
                        Text("\(session.sure.count) pha, \(session.stats.playTime.clock) bóng sống")
                        Spacer()
                        Button("Ghép pha hay", action: highlights).disabled(busy || session.rallies.isEmpty).font(.caption)
                    }
                }
                Section("Cắt chưa đúng?") {
                    Button("Thêm pha tại vị trí đang xem", systemImage: "plus") { addRally() }.disabled(busy)
                    LabeledContent("Độ nhạy") {
                        Slider(value: Binding(get: { 26 - session.threshold }, set: { v in store.update(session.id) { $0.threshold = 26 - v } }), in: 6...20)
                    }
                    Toggle("Giữ cả quả giao hỏng", isOn: Binding(get: { session.keepSingleHits }, set: { v in store.update(session.id) { $0.keepSingleHits = v } }))
                    Button("Cắt lại từ đầu", role: .destructive, action: detect).disabled(busy || !session.hasVideo)
                    Text("Cắt lại sẽ bỏ các chỉnh sửa và kết quả phân tích của buổi này.").font(.caption).foregroundStyle(.secondary)
                }
            }
            .listStyle(.insetGrouped)
            .onChange(of: model.currentIndex) { _, i in
                if let i, session.rallies.indices.contains(i) { withAnimation { proxy.scrollTo(session.rallies[i].id) } }
            }
        }
    }

    private func row(_ i: Int, _ rally: Rally) -> some View {
        HStack {
            Button { model.play(rally) } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Pha \(i + 1)").font(.body.weight(model.currentIndex == i ? .bold : .regular))
                    Text("\(rally.start.clock), dài \(Int(rally.duration.rounded())) giây, \(rally.hits.count) tiếng bóng")
                        .font(.caption).foregroundStyle(.secondary)
                    if rally.isUnsure == true { Text(tr("Chưa chắc là pha bóng", "Not sure this is a rally")).font(.callout) }
                }
                .frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
            }
            if rally.isUnsure == true {
                Button(tr("Giữ", "Keep")) { change(rally) { $0.isUnsure = nil } }.buttonStyle(.bordered).frame(minHeight: 44)
            }
            Button("Đánh dấu", systemImage: rally.isFavorite ? "star.fill" : "star") { change(rally) { $0.isFavorite.toggle(); if $0.isFavorite { $0.isUnsure = nil } } }
            Menu("Thêm", systemImage: "ellipsis.circle") {
                Button("Gửi cho người khác", systemImage: "square.and.arrow.up") { export(rally, "Pha \(i + 1) - \(session.title)", false) }.disabled(busy)
                Button("Lưu vào Ảnh", systemImage: "photo") { export(rally, "Pha \(i + 1)", true) }.disabled(busy)
                Divider()
                Button("Bắt đầu từ vị trí đang xem") { change(rally) { if model.time < $0.end - 0.5 { $0.start = model.time } } }
                Button("Kết thúc ở vị trí đang xem") { change(rally) { if model.time > $0.start + 0.5 { $0.end = model.time } } }
                Button("Bỏ pha này", systemImage: "trash", role: .destructive) {
                    store.update(session.id) { s in s.rallies.removeAll { $0.id == rally.id }; s.analysis[rally.id] = nil }
                }.disabled(busy)
            }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .tint(.primary)
        .listRowBackground(model.currentIndex == i ? Color.green.opacity(0.15) : nil)
    }

    private func change(_ rally: Rally, _ edit: (inout Rally) -> Void) {
        store.update(session.id) { s in
            guard let i = s.rallies.firstIndex(where: { $0.id == rally.id }) else { return }
            edit(&s.rallies[i])
            s.rallies.sort { $0.start < $1.start }
        }
    }

    private func addRally() {
        let start = max(0, model.time - 1)
        store.update(session.id) { s in
            s.rallies.append(Rally(start: start, end: min(s.duration, start + 8)))
            s.rallies.sort { $0.start < $1.start }
        }
    }
}
