import Foundation
import AppKit
import UserNotifications
import HarborCore

/// Routes macOS UserNotification taps for resource alerts directly to the container's Stats tab in Harbor.
final class AlertNotificationRouter: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    static let containerIDUserInfoKey = "harbor.alert.containerID"
    static let targetTabUserInfoKey = "harbor.alert.tab"

    private let onOpenContainerStats: @Sendable (String) -> Void

    init(onOpenContainerStats: @escaping @Sendable (String) -> Void) {
        self.onOpenContainerStats = onOpenContainerStats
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
        }
        completionHandler()
    }
}
