import SwiftUI

@main
struct TennisApp: App {
    @State private var store = Store()
    @State private var tab = 0

    var body: some Scene {
        WindowGroup {
            TabView(selection: $tab) {
                SessionsView().tabItem { Label("Buổi tập", systemImage: "video") }.tag(0)
                MatchesView().tabItem { Label("Tính điểm", systemImage: "sportscourt") }.tag(1)
                TrendsView().tabItem { Label("Tiến bộ", systemImage: "chart.line.uptrend.xyaxis") }.tag(2)
            }
            .environment(store)
            .tint(Color(red: 0.05, green: 0.52, blue: 0.36))
            #if DEBUG
            .onAppear {
                if Demo.tab == "trends" { tab = 2 }
                if Demo.tab == "matches" { tab = 1 }
            }
            #endif
        }
    }
}
