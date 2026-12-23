import UserNotifications

/// Muestra los avisos con las notificaciones de macOS. Son locales: no salen del Mac.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()
    private nonisolated static let kindKey = "kind"
    private var onOpen: (ReviewNews.Kind) -> Void = { _ in }

    /// Antes de que la app termine de abrirse, para recibir el aviso que la abrió.
    func start(onOpen: @escaping (ReviewNews.Kind) -> Void) {
        self.onOpen = onOpen
        UNUserNotificationCenter.current().delegate = self
    }

    /// Pide permiso; macOS solo pregunta la primera vez.
    static func requestPermission() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
    }

    func post(_ notice: ReviewNotice) {
        let content = UNMutableNotificationContent()
        content.title = notice.title
        content.body = notice.body
        content.sound = .default
        content.userInfo = [Self.kindKey: notice.kind.rawValue]
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        )
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        guard let value = response.notification.request.content.userInfo[Self.kindKey] as? String,
              let kind = ReviewNews.Kind(rawValue: value) else { return }
        await MainActor.run { onOpen(kind) }
    }
}
