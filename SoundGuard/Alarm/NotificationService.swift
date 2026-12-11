import Foundation
import UniformTypeIdentifiers
import UserNotifications

final class NotificationService: NSObject, UNUserNotificationCenterDelegate {
    static let category = "SOUNDGUARD_ALARM"
    private let center = UNUserNotificationCenter.current()
    private var enabled = true

    override init() {
        super.init()
        // Set before the first lock-screen tap. A missing delegate drops the
        // response that should bring the alarm page forward.
        center.delegate = self
    }

    func setEnabled(_ enabled: Bool) {
        self.enabled = enabled
        if !enabled { cancelAll() }
    }

    func requestAuthorization() {
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
        let ack = UNNotificationAction(identifier: "ACK", title: "Open SoundGuard", options: [.foreground])
        let category = UNNotificationCategory(identifier: Self.category, actions: [ack], intentIdentifiers: [], options: [])
        center.setNotificationCategories([category])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list, .sound])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        completionHandler()
    }

    func startRepeating(snapshot: AlarmSnapshot) {
        cancelAll()
        guard enabled else { return }
        for index in 0..<12 {
            let content = UNMutableNotificationContent()
            content.title = "SOUNDGUARD ALARM"
            var body = "\(snapshot.soundName) detected. Unlock and open SoundGuard to acknowledge. The alarm stays on until you do."
            if let attachment = proofAttachment(id: snapshot.id, index: index) {
                content.attachments = [attachment]
                body += " The photo shows the object at detection."
            }
            content.body = body
            content.sound = .default
            content.categoryIdentifier = Self.category
            content.interruptionLevel = .timeSensitive
            content.userInfo = ["eventId": snapshot.id.uuidString]
            let delay = max(0.05, Double(index) * 30)
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: delay, repeats: false)
            let request = UNNotificationRequest(
                identifier: "sg-alarm-\(snapshot.id.uuidString)-\(index)",
                content: content,
                trigger: trigger
            )
            center.add(request, withCompletionHandler: nil)
        }
    }

    func cancelAll() {
        center.removeAllPendingNotificationRequests()
        center.removeAllDeliveredNotifications()
    }

    /// Attachment init moves its file. Copy first so the event log still has the original.
    private func proofAttachment(id: UUID, index: Int) -> UNNotificationAttachment? {
        let source = AlarmProofStore.url(for: id)
        guard AlarmProofStore.exists(id) else { return nil }
        let copy = FileManager.default.temporaryDirectory
            .appendingPathComponent("sg-proof-\(id.uuidString)-\(index).jpg")
        do {
            if FileManager.default.fileExists(atPath: copy.path) {
                try FileManager.default.removeItem(at: copy)
            }
            try FileManager.default.copyItem(at: source, to: copy)
            return try UNNotificationAttachment(
                identifier: "proof-\(index)",
                url: copy,
                options: [UNNotificationAttachmentOptionsTypeHintKey: UTType.jpeg.identifier]
            )
        } catch {
            return nil
        }
    }
}
