import Foundation
import UsageCore
import UserNotifications

/// Posts UsageBar's alerts as macOS notifications.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    private let center = UNUserNotificationCenter.current()

    /// Asks for permission the first time; macOS remembers the answer, which
    /// can be changed later in System Settings › Notifications › UsageBar.
    func start() {
        center.delegate = self
        Task {
            do {
                let granted = try await center.requestAuthorization(options: [.alert, .sound])
                log.info("Notifications \(granted ? "allowed" : "not allowed", privacy: .public)")
            } catch {
                log.error("Notification permission request failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    func post(_ alert: UsageAlert) {
        let content = UNMutableNotificationContent()
        content.title = alert.title
        content.body = alert.body
        content.sound = .default
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        log.info("Alert: \(alert.title, privacy: .public)")
        center.add(request) { error in
            if let error {
                log.error("Couldn't post notification: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Show banners while the app is active too, which it is when the panel is open.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}
