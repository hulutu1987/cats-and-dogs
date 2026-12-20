import Security
import SwiftUI
import UserNotifications

@MainActor final class PushDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate, ObservableObject
{
    @Published var registrationMessage = ""
    @Published private(set) var enabled = false
    private var pendingID: String?
    private var pendingOldRoute = false
    private var identity: String?
    private weak var store: Store?
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }
    func bind(_ store: Store) {
        self.store = store
        guard !store.starting, let user = store.me else {
            if !store.starting {
                identity = nil
                registrationMessage = ""
                enabled = false
            }
            return
        }
        if identity != user.id {
            identity = user.id
            enabled = SecItemCopyMatching(preference(store, user.id) as CFDictionary, nil) == errSecSuccess
            registrationMessage = ""
            if enabled { UIApplication.shared.registerForRemoteNotifications() }
        }
        if pendingOldRoute {
            pendingOldRoute = false
            store.home()
        }
        if let pendingID {
            self.pendingID = nil
            open(id: pendingID, store: store)
        }
    }
    func enable(store: Store) async {
        identity = store.me?.id
        do {
            let granted = try await UNUserNotificationCenter.current().requestAuthorization(options: [
                .alert, .badge, .sound,
            ])
            guard granted else {
                registrationMessage = "系统通知权限未开启。可在系统设置中允许通知。"
                return
            }
            if let id = store.me?.id { setPreference(true, store: store, id: id) }
            registrationMessage = "正在连接系统通知服务…"
            UIApplication.shared.registerForRemoteNotifications()
        } catch { registrationMessage = userMessage(error) }
    }
    private func preference(_ store: Store, _ id: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "local.catsdogs.notification.preference",
            kSecAttrAccount as String: store.api.localNamespace + " " + id,
        ]
    }
    private func setPreference(_ value: Bool, store: Store, id: String) {
        var query = preference(store, id)
        SecItemDelete(query as CFDictionary)
        if value {
            query[kSecValueData as String] = Data([1])
            query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            SecItemAdd(query as CFDictionary, nil)
        }
        enabled = value
    }
    func disable(store: Store) async {
        guard let id = store.me?.id else { return }
        do {
            let _: Empty = try await store.api.call("me/push", "DELETE")
            setPreference(false, store: store, id: id)
            UIApplication.shared.unregisterForRemoteNotifications()
            UNUserNotificationCenter.current().removeAllDeliveredNotifications()
            registrationMessage = "已关闭此设备的系统互动通知。"
        } catch { registrationMessage = userMessage(error) }
    }
    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        guard let store, let identity, enabled, identity == store.me?.id else { return }
        let token = deviceToken.map { String(format: "%02x", $0) }.joined()
        Task {
            do {
                let _: Empty = try await store.api.call("me/push", "PUT", ["platform": "apns", "token": token])
                registrationMessage = "已开启帖子互动通知。"
            } catch { registrationMessage = userMessage(error) }
        }
    }
    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        registrationMessage = "此设备或构建暂时无法接收系统推送。互动仍可在此页查看。"
    }
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        Task { @MainActor in
            defer { completionHandler() }
            let id = response.notification.request.content.userInfo["notificationId"] as? String
            if let id, !id.isEmpty, id.count <= 128,
                id.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" })
            {
                pendingID = id
            } else {
                pendingOldRoute = true
            }
            if let store { bind(store) }
        }
    }
    private func open(id: String, store: Store) {
        store.home()
        Task {
            do {
                let notice: Notice = try await store.api.call("notifications/" + id)
                let _: Empty = try await store.api.call("notifications/" + id + "/read", "POST", [:])
                if let post = notice.postId, notice.kind != "report" {
                    store.navigate(.post(post, notice.commentId))
                } else {
                    store.navigate(.notices)
                }
            } catch { if store.me != nil { store.navigate(.notices) } }
        }
    }
}
