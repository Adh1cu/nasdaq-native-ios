import SwiftUI
import UserNotifications

@main
struct NasdaqDCAApp: App {
    @StateObject private var store = AppStore()
    init() {
        UNUserNotificationCenter.current().delegate = NotificationDelegate.shared
    }
    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .task { await store.load() }
        }
        .backgroundTask(.appRefresh(LimitAlert.taskID)) {
            await store.backgroundRefresh()
        }
    }
}
