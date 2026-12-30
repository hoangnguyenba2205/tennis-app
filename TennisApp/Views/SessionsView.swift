import PhotosUI
import SwiftUI
import TennisCore
import UniformTypeIdentifiers

struct JSONFile: FileDocument {
    static let readableContentTypes = [UTType.json]
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

struct SessionsView: View {
    @Environment(Store.self) private var store
    @Environment(WorkQueue.self) private var work
    @State private var showsRecorder = false
    @State private var picked: PhotosPickerItem?
    @State private var showsFiles = false
    @State private var showsPhotos = false
    @State private var isImporting = false
    @State private var message: String?
    @State private var backup: JSONFile?
    @State private var showsRestore = false
    @State private var toDelete: Session?
    @State private var path: [UUID] = []

    var body: some View {
        NavigationStack(path: $path) {
            List {
                ForEach(store.sessions) { session in
                    NavigationLink(value: session.id) { row(session) }
                        .swipeActions { Button("Xoá", role: .destructive) { toDelete = session } }
                }
            }
            .overlay {
                if store.sessions.isEmpty, !isImporting {
                    ContentUnavailableView {
                        Label("Chưa có buổi tập nào", systemImage: "video.badge.plus")
                    } description: {
                        Text("Đặt máy cố định sau vạch cuối sân, càng cao càng tốt, rồi bấm Quay buổi mới. Có video sẵn thì bấm Nhập video.")
                    } actions: {
                        Button(tr("Xem thử buổi mẫu", "Try the sample session"), action: addSample).font(.headline).frame(minHeight: 44)
                    }
                }
            }
            .overlay {
                if isImporting {
                    ProgressView("Đang chép video...").padding(24).background(.regularMaterial, in: .rect(cornerRadius: 12))
                }
            }
            .safeAreaInset(edge: .bottom) {
                Button { showsRecorder = true } label: {
                    Label(tr("Quay buổi mới", "Record a session"), systemImage: "video.fill").font(.headline).frame(maxWidth: .infinity, minHeight: 50)
                }
                .buttonStyle(.borderedProminent).padding(.horizontal).padding(.bottom, 8)
            }
            .fullScreenCover(isPresented: $showsRecorder) { RecordView { add($0) } }
            #if DEBUG
            .fullScreenCover(isPresented: .constant(Demo.tab.hasPrefix("rec"))) {
                RecordView(onSaved: { _ in }, sample: Demo.tab == "rec1" ? .framing : Demo.tab == "rec2" ? .bad : .recording)
            }
            #endif
            .navigationTitle("Buổi tập")
            .navigationDestination(for: UUID.self) { id in
                if let session = store.session(id) { SessionView(session: session) }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Menu(tr("Sao lưu", "Backup")) {
                        Button("Sao lưu dữ liệu ra Tệp hoặc OneDrive", systemImage: "square.and.arrow.up") {
                            do { backup = JSONFile(data: try store.backupData()) } catch { message = error.localizedDescription }
                        }
                        Button("Khôi phục từ bản sao lưu", systemImage: "square.and.arrow.down") { showsRestore = true }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu(tr("Nhập video", "Import video")) {
                        Button(tr("Từ Ảnh", "From Photos"), systemImage: "photo") { showsPhotos = true }
                        Button(tr("Từ Tệp", "From Files"), systemImage: "folder") { showsFiles = true }
                    }
                }
            }
            .photosPicker(isPresented: $showsPhotos, selection: $picked, matching: .videos, preferredItemEncoding: .current)
            .disabled(isImporting)
        }
        #if DEBUG
        .task { if let id = await Demo.run(store, work), Demo.tab != "home" { path = [id] } }
        #endif
        .onChange(of: picked) { _, item in
            guard let item else { return }
            picked = nil
            run {
                guard let video = try await item.loadTransferable(type: PickedVideo.self) else { throw AppError.noVideo }
                add(try await VideoImport.session(fileName: video.fileName))
            }
        }
        .fileImporter(isPresented: $showsFiles, allowedContentTypes: [.movie]) { result in
            run { add(try await VideoImport.session(fileName: try await SessionsView.copy(result.get()))) }
        }
        // Mỗi view chỉ nhận một fileImporter, nên cái thứ hai nằm ở nền.
        .background {
            Color.clear.fileImporter(isPresented: $showsRestore, allowedContentTypes: [.json]) { result in
                do {
                    let url = try result.get()
                    let access = url.startAccessingSecurityScopedResource()
                    defer { if access { url.stopAccessingSecurityScopedResource() } }
                    message = "Đã thêm \(try store.restore(from: Data(contentsOf: url))) mục. Buổi thiếu video thì mở ra để chọn lại video."
                } catch { message = "Không khôi phục được: \(error.localizedDescription)" }
            }
        }
        .fileExporter(isPresented: Binding(get: { backup != nil }, set: { if !$0 { backup = nil } }), document: backup,
                      contentType: .json, defaultFilename: "Tennis-\(Date().formatted(.iso8601.year().month().day()))") { result in
            if case .failure(let error) = result { message = error.localizedDescription }
        }
        .confirmationDialog("Xoá buổi này và video trong app? Video gốc trong Ảnh không bị ảnh hưởng.",
                            isPresented: Binding(get: { toDelete != nil }, set: { if !$0 { toDelete = nil } }), titleVisibility: .visible) {
            Button("Xoá", role: .destructive) { if let s = toDelete { work.cancel(s.id); store.delete(s) } }
        }
        .alert("Thông báo", isPresented: Binding(get: { message != nil || store.errorText != nil },
                                                 set: { if !$0 { message = nil; store.errorText = nil } })) {
        } message: { Text(message ?? store.errorText ?? "") }
    }

    private func add(_ session: Session) {
        store.add(session)
        work.add(session.id)
        path = [session.id]
    }

    private func addSample() {
        guard let url = Bundle.main.url(forResource: "buoi-mau", withExtension: "mp4") else { return }
        run {
            var s = try await VideoImport.session(fileName: try VideoImport.copy(url), date: Date())
            s.title = tr("Buổi mẫu (hình mô phỏng)", "Sample session (simulated)")
            s.isSample = true
            add(s)
        }
    }

    private func row(_ s: Session) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(s.title).font(.headline)
            Text(s.detectionDone ? "\(s.sure.count) pha, dài \(s.duration.clock)" : "Chưa cắt pha, dài \(s.duration.clock)")
                .font(.callout).foregroundStyle(.secondary)
            if let now = work.status, now.session == s.id {
                ProgressView(value: now.fraction) { Text("\(now.title). \(now.remainingText)").font(.callout) }
            } else if s.needsWork == true, s.hasVideo {
                Text(tr("Đang chờ xử lý", "Waiting")).font(.callout).foregroundStyle(.secondary)
            }
            if !s.hasVideo { Text("Thiếu video").font(.callout).foregroundStyle(.orange) }
        }
    }

    static func copy(_ url: URL) async throws -> String {
        try await Task.detached {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            return try VideoImport.copy(url)
        }.value
    }

    private func run(_ work: @escaping @MainActor () async throws -> Void) {
        isImporting = true
        Task {
            do { try await work() } catch { message = error.localizedDescription }
            isImporting = false
        }
    }
}

extension Double {
    /// 3725 -> "1:02:05"
    var clock: String {
        let s = Int(rounded())
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
}
