import UserNotifications

@MainActor
final class ServiceNotifications: NSObject, UNUserNotificationCenterDelegate {
    var openCommandResult: ((UUID) -> Void)?
    private var authorization: Task<Void, Never>?

    func install() {
        UNUserNotificationCenter.current().delegate = self
    }

    func prepare() {
        guard authorization == nil else { return }
        authorization = Task {
            do {
                _ = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
            } catch {
                NSLog("ServiceSwitch notification authorization failed: %@", error.localizedDescription)
            }
        }
    }

    func post(_ service: Service, _ incident: ServiceIncident) {
        prepare()
        Task {
            await authorization?.value
            let center = UNUserNotificationCenter.current()
            let settings = await center.notificationSettings()
            guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else { return }
            let content = UNMutableNotificationContent()
            switch incident {
            case .commandCompleted(let outcome):
                content.title = service.name
                content.body = outcome.label
                content.userInfo = ["commandResultID": service.id.uuidString]
            case .startupFailure(let reason):
                content.title = L10n.format("%@ couldn’t start", L10n.isolate(service.name))
                content.body = reason
            case .unexpectedExit(let reason):
                content.title = L10n.format("%@ stopped unexpectedly", L10n.isolate(service.name))
                content.body = reason
            }
            content.sound = .default
            let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
            do {
                try await center.add(request)
            } catch {
                NSLog("ServiceSwitch notification delivery failed: %@", error.localizedDescription)
            }
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
              let value = response.notification.request.content.userInfo["commandResultID"] as? String,
              let id = UUID(uuidString: value) else { return }
        await MainActor.run { openCommandResult?(id) }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }
}
