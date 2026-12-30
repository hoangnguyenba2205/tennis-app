import AVFoundation
import BackgroundTasks
import TennisCore
import UIKit
import UserNotifications

/// Xử lý lần lượt từng buổi: cắt pha, tìm sân, phân tích từng pha.
/// Lưu sau mỗi pha nên tắt app lúc nào cũng chỉ mất tối đa pha đang làm; mở lại là làm tiếp.
@MainActor @Observable
final class WorkQueue {
    enum Step: Sendable { case rallies, court, sight, analysis }
    struct Status: Equatable {
        var session: UUID
        var step: Step
        /// 0...1 cho cả buổi.
        var fraction = 0.0
        /// Giây; nil khi chưa đủ dữ liệu để ước lượng.
        var remaining: Double?
        var isPaused = false
    }

    private(set) var status: Status?
    private(set) var errors: [UUID: String] = [:]

    @ObservationIgnored private let store: Store
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var stepStarted = Date()
    @ObservationIgnored private var stepBase = 0.0
    @ObservationIgnored private var shortTask = UIBackgroundTaskIdentifier.invalid
    @ObservationIgnored private var longTask: BGTask?
    @ObservationIgnored private var isForeground = true
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    nonisolated private static var taskID: String { (Bundle.main.bundleIdentifier ?? "") + ".xuly" }
    @ObservationIgnored private var canContinue = false

    init(store: Store) {
        self.store = store
        let centre = NotificationCenter.default
        observers = [
            centre.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.leave() }
            },
            centre.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.comeBack() }
            },
        ]
        if #available(iOS 26, *) {
            // Ký lại IPA có thể đổi bundle id; khi đó mã này không còn được phép và app tự dùng cách dự phòng.
            let allowed = Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String] ?? []
            if allowed.contains(Self.taskID) {
                canContinue = BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.taskID, using: .main) { [weak self] task in
                    MainActor.assumeIsolated { self?.began(task) }
                }
            }
        }
    }

    func isWorking(on id: UUID) -> Bool { status?.session == id }

    /// `restart`: bỏ kết quả cũ, cắt pha lại từ đầu.
    func add(_ id: UUID, restart: Bool = false) {
        if restart, isWorking(on: id) { task?.cancel(); task = nil; status = nil }
        errors[id] = nil
        store.update(id) {
            if restart { $0.detectionDone = false; $0.workSeconds = nil; $0.sight = nil; $0.rallies = []; $0.analysis = [:]; $0.players = [] }
            $0.needsWork = true
        }
        askToNotify()
        run()
    }

    /// Gọi lúc mở app.
    func resume() { run() }

    func cancel(_ id: UUID) {
        store.update(id) { $0.needsWork = nil }
        guard isWorking(on: id) else { return }
        task?.cancel()
        task = nil
        status = nil
        run()
    }

    private func run() {
        guard task == nil, let next = store.sessions.first(where: { $0.needsWork == true && $0.hasVideo }) else {
            if task == nil { finishBackground(success: true) }
            return
        }
        UIApplication.shared.isIdleTimerDisabled = true
        requestLongTask()
        status = Status(session: next.id, step: .rallies)
        task = Task { [weak self] in
            var message: String?
            let began = Date()
            defer { self?.store.update(next.id) { $0.workSeconds = ($0.workSeconds ?? 0) + Date().timeIntervalSince(began) } }
            do { try await self?.process(next.id) } catch is CancellationError { return } catch { message = error.localizedDescription }
            guard !Task.isCancelled, let self else { return }
            store.update(next.id) { $0.needsWork = nil }
            errors[next.id] = message
            notify(next.id, message)
            task = nil
            status = nil
            UIApplication.shared.isIdleTimerDisabled = false
            run()
        }
    }

    // MARK: Các bước

    private func process(_ id: UUID) async throws {
        guard let s = store.session(id) else { return }
        if !s.detectionDone {
            if s.sight == nil {
                enter(.rallies, at: 0)
                var byEar: [Rally] = [], hits: [Hit] = []
                do {
                    (byEar, hits) = try await retrying { report in
                        try await RallyDetector.detect(url: s.videoURL, duration: s.duration, threshold: s.threshold,
                                                       keepSingleHits: s.keepSingleHits, progress: report)
                    } progress: { [weak self] v in self?.report(v * 0.1) }
                } catch AppError.noAudio {}
                // Không nghe được pha nào (bị lồng nhạc, tắt micro) thì xem hết video.
                let parts = RallyRefiner.parts(around: byEar.isEmpty ? [] : hits, duration: s.duration)
                store.update(id) { $0.sight = SightProgress(byEar: byEar, hits: byEar.isEmpty ? [] : hits, parts: parts) }
            }
            try await findCourt(id)
            try await lookForBall(id)
        }
        try await findCourt(id)
        let base = 0.5
        enter(.analysis, at: base)
        let all = max(0.1, (store.session(id)?.rallies ?? []).map(\.duration).reduce(0, +))
        while let now = store.session(id), let rally = (now.sure + now.unsure).first(where: { now.analysis[$0.id] == nil }) {
            let done = now.rallies.filter { now.analysis[$0.id] != nil }.map(\.duration).reduce(0, +)
            let (result, players) = try await retrying { report in
                var players = now.players
                let analyzer = RallyAnalyzer(session: await VideoImport.following(now, at: [(rally.start + rally.end) / 2]))
                let known = now.sight?.shots.filter { $0.start >= rally.start && $0.start < rally.end }
                let result = try await analyzer.analyze(rally, known: known, players: &players, progress: report)
                if analyzer.posesFailed, await UIApplication.shared.applicationState == .background { throw Paused() }
                return (result, players)
            } progress: { [weak self] v in self?.report(base + (1 - base) * (done + v * rally.duration) / all) }
            // Pha có thể đã bị sửa hoặc xoá trong lúc chờ: chỉ ghi khi hai mép còn như cũ.
            store.update(id) { s in
                guard let same = s.rallies.first(where: { $0.id == rally.id }), same.start == rally.start, same.end == rally.end else { return }
                s.analysis[rally.id] = result
                s.players = players
            }
        }
        store.update(id) { $0.sight = nil }
    }

    /// Dò bóng ở các đoạn có tiếng rồi mới chốt mép từng pha. Lưu sau mỗi đoạn.
    private func lookForBall(_ id: UUID) async throws {
        enter(.sight, at: 0.12)
        while let now = store.session(id), let sight = now.sight, sight.done < sight.parts.count {
            let part = sight.parts[sight.done]
            let length = { (r: ClosedRange<Double>) in r.upperBound - r.lowerBound }
            let all = max(1, sight.parts.map(length).reduce(0, +)), before = sight.parts.prefix(sight.done).map(length).reduce(0, +)
            let looks = [0.2, 0.5, 0.8].map { part.lowerBound + $0 * length(part) }
            let found = try await retrying { report in
                let here = await VideoImport.following(now, at: looks)
                return try await RallyAnalyzer.scan(here, part, hits: sight.hits.map(\.time), progress: report)
            } progress: { [weak self] v in self?.report(0.12 + 0.38 * (before + v * length(part)) / all) }
            store.update(id) { s in
                guard var sight = s.sight else { return }
                sight.shots += found.shots
                sight.cues = (sight.cues ?? []) + found.cues
                sight.done += 1
                s.sight = sight
            }
        }
        store.update(id) { s in
            guard let sight = s.sight else { return }
            var found = RallyRefiner(keepSingleHits: s.keepSingleHits).refine(shots: sight.shots, cues: sight.cues ?? sight.shots, hits: sight.hits, duration: s.duration)
            // Hình gần như không thấy bóng (máy quá xa, quá tối): tin tiếng hơn.
            if found.filter({ $0.isUnsure != true }).count * 4 < sight.byEar.count { found = sight.byEar }
            s.rallies = found
            s.analysis = [:]
            s.players = []
            s.detectionDone = true
            s.cutBySight = sight.byEar.isEmpty ? true : nil
        }
    }

    private func findCourt(_ id: UUID) async throws {
        guard let input = store.session(id), input.calibration == nil, input.framing == nil || input.framing == .noCourt else { return }
        enter(.court, at: 0.1)
        let court = await Task.detached(priority: .userInitiated) { await VideoImport.findCourt(input) }.value
        try Task.checkCancellation()
        store.update(id) { $0.calibration = court?.calibration; $0.framing = FramingAdvice.check(court) }
    }

    private struct Paused: Error {}

    /// iOS có thể cắt việc đọc video khi app ra nền. Chờ người dùng quay lại rồi làm lại đúng bước đó.
    private func retrying<T: Sendable>(_ work: @escaping @Sendable (@escaping @Sendable (Double) -> Void) async throws -> T,
                                       progress: @escaping @MainActor (Double) -> Void) async throws -> T {
        var attempts = 0
        while true {
            let job = Task.detached(priority: .userInitiated) { try await work { v in Task { @MainActor in progress(v) } } }
            do {
                return try await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() }
            } catch {
                if error is CancellationError || Task.isCancelled { throw CancellationError() }
                if case AppError.noAudio = error { throw error }
                attempts += 1
                let wasAway = !isForeground || error is Paused
                if !wasAway, attempts >= 2 { throw error }
                if !isForeground {
                    status?.isPaused = true
                    finishBackground(success: false)
                    while !isForeground { try await Task.sleep(for: .seconds(1)) }
                    status?.isPaused = false
                }
            }
        }
    }

    // MARK: Tiến độ

    private func enter(_ step: Step, at fraction: Double) {
        status?.step = step
        status?.fraction = fraction
        status?.remaining = nil
        stepStarted = Date()
        stepBase = fraction
    }

    private func report(_ value: Double) {
        guard var now = status, value > now.fraction else { return }
        now.fraction = value
        let spent = Date().timeIntervalSince(stepStarted)
        // Lúc cắt pha chưa biết phần phân tích dài bao nhiêu nên chưa đoán.
        if now.step == .analysis, spent > 3, value - stepBase > 0.01 {
            let left = spent / (value - stepBase) * (1 - value)
            now.remaining = now.remaining.map { $0 * 0.8 + left * 0.2 } ?? left
        }
        status = now
        if #available(iOS 26, *), let long = longTask as? BGContinuedProcessingTask {
            long.progress.totalUnitCount = 1000
            long.progress.completedUnitCount = Int64(value * 1000)
        }
    }

    // MARK: Rời app

    private func leave() {
        isForeground = false
        guard task != nil, longTask == nil else { return }
        // Không có quyền chạy lâu: xin khoảng nửa phút, sau đó iOS tạm dừng và app làm tiếp khi mở lại.
        shortTask = UIApplication.shared.beginBackgroundTask { [weak self] in MainActor.assumeIsolated { self?.endShortTask() } }
    }

    private func comeBack() {
        isForeground = true
        endShortTask()
        // Thời gian bị tạm dừng không tính vào ước lượng.
        stepStarted = Date()
        stepBase = status?.fraction ?? 0
        status?.remaining = nil
        run()
    }

    private func endShortTask() {
        guard shortTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(shortTask)
        shortTask = .invalid
    }

    private func requestLongTask() {
        guard canContinue, longTask == nil, isForeground else { return }
        if #available(iOS 26, *) {
            let request = BGContinuedProcessingTaskRequest(identifier: Self.taskID, title: tr("Đang xử lý buổi tập", "Processing session"),
                                                           subtitle: tr("Có thể rời app", "You can leave the app"))
            request.strategy = .fail
            try? BGTaskScheduler.shared.submit(request)
        }
    }

    private func began(_ new: BGTask) {
        guard task != nil else { new.setTaskCompleted(success: true); return }
        longTask = new
        // Người dùng bấm dừng ở màn hình khoá hoặc iOS cần tài nguyên: việc còn lại chờ tới lần mở app sau.
        new.expirationHandler = { [weak self] in Task { @MainActor in self?.finishBackground(success: false) } }
    }

    private func finishBackground(success: Bool) {
        longTask?.setTaskCompleted(success: success)
        longTask = nil
        endShortTask()
    }

    // MARK: Thông báo

    private func askToNotify() {
        #if DEBUG
        if Demo.video != nil { return }
        #endif
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    private func notify(_ id: UUID, _ error: String?) {
        guard !isForeground, let s = store.session(id) else { return }
        let content = UNMutableNotificationContent()
        content.title = error == nil ? tr("Đã xử lý xong", "Processing finished") : tr("Chưa xử lý xong", "Processing stopped")
        content.body = error ?? tr("\(s.title): \(s.sure.count) pha bóng.", "\(s.title): \(s.sure.count) rallies.")
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id.uuidString, content: content, trigger: nil))
    }
}

extension WorkQueue.Status {
    var title: String {
        if isPaused { return tr("Tạm dừng, mở app để làm tiếp", "Paused, open the app to continue") }
        switch step {
        case .rallies: return tr("Đang nghe tiếng bóng để cắt pha", "Listening for hits to cut rallies")
        case .court: return tr("Đang tìm sân trong hình", "Finding the court")
        case .sight: return tr("Đang dò bóng để cắt đúng từng pha", "Following the ball to cut each rally")
        case .analysis: return tr("Đang xem từng pha", "Analysing rallies")
        }
    }
    var remainingText: String {
        guard let remaining, !isPaused else { return tr("Đang ước lượng thời gian", "Estimating time") }
        let minutes = Int((remaining / 60).rounded(.up))
        return remaining < 50 ? tr("Còn dưới 1 phút", "Less than a minute left") : tr("Còn khoảng \(minutes) phút", "About \(minutes) min left")
    }
}
