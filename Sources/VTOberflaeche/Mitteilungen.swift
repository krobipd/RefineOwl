// Mitteilungen von macOS.
import Foundation
import UserNotifications
import os

/// Mitteilungen (UserNotifications). Laut Apple zeigt macOS die Mitteilungen einer App im Vordergrund nur, wenn sie auf
/// willPresent antwortet (bis 1.3.2 fehlte die Antwort). Der Vermittler muss vor dem
/// Ende des App-Starts gesetzt sein (AppDelegate); die Erlaubnis wird wie bisher beim ersten Lauf erfragt.
public final class Mitteilungen: NSObject, UNUserNotificationCenterDelegate, Sendable {
    public static let shared = Mitteilungen()
    static let log = Logger(subsystem: "app.refineowl", category: "Mitteilungen")
    public static func vermittlerSetzen() { UNUserNotificationCenter.current().delegate = shared }
    static func anmelden() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { erlaubt, fehler in
            UNUserNotificationCenter.current().getNotificationSettings { s in
                Mitteilungen.log.notice("Mitteilungen erlaubt: \(erlaubt, privacy: .public), Status \(s.authorizationStatus.rawValue, privacy: .public), Banner \(s.alertSetting.rawValue, privacy: .public), Fehler: \(fehler.map { "\($0)" } ?? "-", privacy: .public)")
            }
        }
    }
    public func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                       withCompletionHandler fertig: @escaping (UNNotificationPresentationOptions) -> Void) {
        Mitteilungen.log.notice("willPresent: anzeigen mit Ton - \(notification.request.content.title, privacy: .public)")
        fertig([.banner, .list, .sound])
    }
}
