import SwiftUI

@main
struct TennisApp: App {
    @State private var store = Store()

    var body: some Scene {
        WindowGroup {
            TabView {
                SessionsView().tabItem { Label("Buổi tập", systemImage: "video") }
                MatchesView().tabItem { Label("Tính điểm", systemImage: "sportscourt") }
                TrendsView().tabItem { Label("Tiến bộ", systemImage: "chart.line.uptrend.xyaxis") }
            }
            .environment(store)
        }
    }
}
