import SwiftUI
import ScheduleCore

@main
struct ScheduleStatsApp: App {
    @StateObject private var store = ScheduleStore()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(store)
                .onOpenURL { url in
                    store.importFile(from: url)
                }
        }
    }
}
