import Foundation
import OpticianCore
import UserNotifications

/// Posts Optician's alerts as macOS notifications.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    /// Notification Center needs an app bundle: a bare binary (`swift run`)
    /// would crash asking for it, so it goes without notifications.
    private let center: UNUserNotificationCenter? =
        Bundle.main.bundleURL.pathExtension == "app" ? .current() : nil

    /// Asks for permission the first time; macOS remembers the answer, which
    /// can be changed later in System Settings › Notifications › Optician.
    func start() {
        guard let center else {
            log.notice("Not running from an app bundle; notifications are off")
            return
        }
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
        log.notice("Alert: \(alert.title, privacy: .public)")
        center?.add(request) { error in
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
