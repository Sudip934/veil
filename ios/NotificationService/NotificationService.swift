import Foundation
import UserNotifications

final class NotificationService: UNNotificationServiceExtension {
  private let completionLock = NSLock()
  private var handler: ((UNNotificationContent) -> Void)?
  private var fallback: UNMutableNotificationContent?

  override func didReceive(_ request: UNNotificationRequest,
                          withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
    let generic = (request.content.mutableCopy() as? UNMutableNotificationContent) ?? UNMutableNotificationContent()
    generic.title = "Veil"
    generic.subtitle = ""
    let rawCount = (request.content.userInfo["count"] as? String).flatMap(Int.init) ?? 1
    let count = max(1, min(rawCount, 9999))
    generic.body = "You have \(count) new \(count == 1 ? "message" : "messages")."
    generic.threadIdentifier = "veil_messages"
    generic.categoryIdentifier = ""
    generic.attachments = []
    generic.summaryArgument = ""
    completionLock.lock()
    handler = contentHandler
    fallback = generic
    completionLock.unlock()

    do {
      guard VeilNotificationKeyStore.previewsAllowed(),
            let recipient = try VeilNotificationKeyStore.recipient() else {
        finish(generic); return
      }
      let preview = try VeilNotificationPreviewDecoder.open(userInfo: request.content.userInfo,
        privateKey: recipient.key, deviceId: recipient.device,
        trustedKeys: { try VeilNotificationKeyStore.trustedKeys(roomId: $0) })
      // A settings/PIN change can race a notification extension in another process.
      guard VeilNotificationKeyStore.previewsAllowed(),
            let currentRecipient = try VeilNotificationKeyStore.recipient(),
            currentRecipient.device == recipient.device,
            currentRecipient.key == recipient.key,
            let visible = generic.mutableCopy() as? UNMutableNotificationContent else {
        finish(generic); return
      }
      visible.title = preview.server
      visible.body = "\(preview.nickname): \(preview.text)"
      finish(visible)
    } catch {
      // No failure, bad signature, missing key, or unknown member reveals content.
      finish(generic)
    }
  }

  override func serviceExtensionTimeWillExpire() {
    completionLock.lock()
    let content = fallback
    completionLock.unlock()
    if let content = content { finish(content) }
  }

  private func finish(_ content: UNNotificationContent) {
    completionLock.lock()
    let completion = handler
    handler = nil
    completionLock.unlock()
    completion?(content)
  }
}
