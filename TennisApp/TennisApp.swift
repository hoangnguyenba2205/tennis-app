import SwiftUI

@main
struct TennisApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var store: Store
    @State private var work: WorkQueue
    @State private var tab = 0

    init() {
        let store = Store()
        UISegmentedControl.appearance().setTitleTextAttributes([.font: UIFont.preferredFont(forTextStyle: .callout)], for: .normal)
        _store = State(initialValue: store)
        _work = State(initialValue: WorkQueue(store: store))
    }

    var body: some Scene {
        WindowGroup {
            TabView(selection: $tab) {
                SessionsView().tabItem { Label("Buổi tập", systemImage: "video") }.tag(0)
                MatchesView().tabItem { Label("Tính điểm", systemImage: "tennis.racket") }.tag(1)
                TrendsView().tabItem { Label("Tiến bộ", systemImage: "chart.line.uptrend.xyaxis") }.tag(2)
            }
            .environment(store)
            .environment(work)
            .task {
                await store.recoverRecordings()
                work.resume()
            }
            .tint(Color(red: 0.05, green: 0.52, blue: 0.36))
            #if DEBUG
            .onAppear {
                if Demo.tab == "trends" { tab = 2 }
                if ["matches", "newmatch", "join"].contains(Demo.tab) || Demo.tab.hasPrefix("ump") { tab = 1 }
                if Demo.tab == "link" {
                    Task { try? await Umpire.linkTest().write(to: Store.documents.appendingPathComponent("link.txt"), atomically: true, encoding: .utf8) }
                }
            }
            #endif
        }
    }
}
