// Nur eine laufende App je Benutzer.
import Foundation
import AppKit
import VTCore

/// Die App laeuft je Benutzer nur einmal. macOS verhindert nur den zweiten Start derselben Datei; eine zweite Kopie (z. B. in Downloads und in
/// Programme) startete trotzdem und loeschte der ersten die Zwischendateien mitten im Kodieren (nachgestellt 22.12.).
public enum Einzelstart {
    /// true = diese Kopie hat die Sperre (gilt bis zum Prozessende, auch nach einem Absturz gibt macOS sie frei)
    public static let einzige: Bool = {
        try? FileManager.default.createDirectory(at: Ablage.daten, withIntermediateDirectories: true)
        let d = open(Ablage.daten.appendingPathComponent("laeuft-\(ProcessInfo.processInfo.processName).sperre", isDirectory: false).path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        return d < 0 || flock(d, LOCK_EX | LOCK_NB) == 0
    }()
    /// laeuft schon eine andere Kopie: deren Fenster nach vorn holen und diese beenden
    @MainActor public static func sicherstellen() {
        if einzige { return }
        let ich = ProcessInfo.processInfo.processIdentifier
        NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "").first { $0.processIdentifier != ich }?.activate()
        exit(0)
    }
}
