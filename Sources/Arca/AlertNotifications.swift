import Foundation
import AppKit
import UserNotifications
import ArcaCore

/// Routes macOS UserNotification taps: a resource alert opens the container's Stats tab, any other notification (a
/// finished job) the main window, which may be closed while Arca keeps running.
final class AlertNotificationRouter: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    static let containerIDUserInfoKey = "arca.alert.containerID"
    static let targetTabUserInfoKey = "arca.alert.tab"

    private let onOpenContainerStats: @Sendable (String) -> Void
    private let onOpenArca: @Sendable () -> Void

    init(onOpenContainerStats: @escaping @Sendable (String) -> Void, onOpenArca: @escaping @Sendable () -> Void) {
        self.onOpenContainerStats = onOpenContainerStats
        self.onOpenArca = onOpenArca
        super.init()
    }

    func installIfBundled() {
        // Guard against unbundled test/CLI launches where UNUserNotificationCenter asserts.
        guard Bundle.main.bundleIdentifier != nil else { return }
        UNUserNotificationCenter.current().delegate = self
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        if notification.request.content.userInfo[Self.containerIDUserInfoKey] != nil {
            completionHandler([.banner, .list, .sound])
        } else {
            completionHandler([.banner, .sound])
        }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let userInfo = response.notification.request.content.userInfo
        if let containerID = userInfo[Self.containerIDUserInfoKey] as? String, !containerID.isEmpty {
            onOpenContainerStats(containerID)
        } else if response.actionIdentifier == UNNotificationDefaultActionIdentifier {
            onOpenArca()
        }
        completionHandler()
    }
}
