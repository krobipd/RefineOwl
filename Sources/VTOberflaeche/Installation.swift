// Fehlende Werkzeuge nachinstallieren.
// Homebrew fehlt -> offizielles Homebrew.pkg (Developer ID, von Apple notarisiert; am 07.12. geprueft) laden, Signatur
// pruefen, oeffnen (macOS-Installer fragt einmal nach dem Passwort), warten bis er fertig ist. Danach brew install.
import Foundation
import AppKit
import VTCore

enum Installation {
    static let pkgURL = URL(string: "https://github.com/Homebrew/brew/releases/latest/download/Homebrew.pkg")!

    /// `abbruch`: Beenden der App bricht die Installation ab (brew wird beendet, das Warten auf den Installer endet)
    static func ausfuehren(brewFehlt: Bool, abbruch: Abbruch, zeile: @escaping @Sendable (String) -> Void) async throws {
        var brew = Testschalter.wert("KEIN_BREW") == "1" ? nil : findeBrew()
        if brew == nil {
            zeile(String(localized: "Lade den offiziellen Homebrew-Installer …"))
            let (tmp, antwort) = try await URLSession.shared.download(from: pkgURL)
            guard (antwort as? HTTPURLResponse)?.statusCode == 200 else { throw VTFehler("Homebrew-Installer konnte nicht geladen werden", anzeige: "Der Homebrew-Installer konnte nicht geladen werden") }
            let pkg = FileManager.default.temporaryDirectory.appendingPathComponent("Homebrew.pkg")
            try? FileManager.default.removeItem(at: pkg)
            try FileManager.default.moveItem(at: tmp, to: pkg)
            let sig = try lauf(["/usr/sbin/pkgutil", "--check-signature", pkg.path], pruefen: false).ausgabe
            guard sig.contains("Developer ID Installer"), sig.contains("Notarization: trusted") else {
                throw VTFehler("Homebrew-Installer ist nicht wie erwartet von Apple notarisiert - abgebrochen",
                               anzeige: "Der Homebrew-Installer ist nicht wie erwartet von Apple notarisiert – abgebrochen")
            }
            if Testschalter.wert("NUR_PKG_PRUEFEN") == "1" {   // Test: nur laden + Signatur pruefen
                zeile("TEST: Homebrew.pkg geladen und Signatur geprüft (\(sig.contains("Notarization: trusted") ? "notarisiert" : "?")) - nicht geöffnet")
                try? FileManager.default.removeItem(at: pkg)
                return
            }
            zeile(String(localized: "Installer geöffnet: bitte im Installationsfenster durchklicken, der Mac fragt einmal nach deinem Passwort."))
            let installer = try await NSWorkspace.shared.open(pkg, configuration: NSWorkspace.OpenConfiguration())
            // Warten ohne eigene Zeitgrenze, jede Sekunde nachsehen. Fertig ist Homebrew erst mit der Quittung von macOS: die Datei
            // brew liegt schon da, waehrend das Skript des Pakets noch arbeitet (bis 1.4.4 ging es dann zu frueh weiter). Wird der
            // Installer geschlossen, ohne dass Homebrew da ist, ist das ein Fehler (bis 1.4.4 wartete die App fuer immer).
            while true {
                try abbruch.pruefe()
                let geschlossen = installer.isTerminated   // vor der Suche nach brew abfragen, sonst Luecke dazwischen
                if let b = findeBrew(), geschlossen || homebrewQuittung() { brew = b; break }
                if geschlossen {
                    try? FileManager.default.removeItem(at: pkg)
                    throw VTFehler("Homebrew-Installer geschlossen, bevor Homebrew installiert war",
                                   anzeige: "Der Homebrew-Installer wurde geschlossen, bevor Homebrew installiert war.", art: .werkzeug)
                }
                try await Task.sleep(for: .seconds(1))
            }
            zeile(String(localized: "Homebrew ist installiert."))
            try? FileManager.default.removeItem(at: pkg)
        }
        let dir = (brew! as NSString).deletingLastPathComponent
        if !Werkzeuge.suchpfad.contains(dir) { Werkzeuge.suchpfad.insert(dir, at: 0) }
        let fehlt = Array(Set(pruefeWerkzeuge().filter { !$0.vorhanden }.map { $0.formel })).sorted()
        if fehlt.isEmpty { try await startPruefen(abbruch, nil); return }
        zeile(String(localized: "Installiere per Homebrew: \(fehlt.joined(separator: ", ")) …"))
        let p = Process()
        p.executableURL = URL(fileURLWithPath: brew!); p.arguments = ["install"] + fehlt
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = Werkzeuge.suchpfad.joined(separator: ":"); env["HOMEBREW_NO_ENV_HINTS"] = "1"
        p.environment = env
        let rohr = Pipe()
        p.standardOutput = rohr; p.standardError = rohr; p.standardInput = FileHandle.nullDevice
        let puffer = Puffer()
        // bis zum Ende des Datenstroms lesen, damit die letzten Zeilen (der Grund eines Fehlers) nicht verloren gehen
        let gelesen = DispatchGroup()
        gelesen.enter()
        rohr.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; gelesen.leave(); return }
            for z in puffer.zeilen(d) where !z.trimmingCharacters(in: .whitespaces).isEmpty { zeile(z) }
        }
        try await imEigenenFaden {
            try abbruch.pruefe()
            try p.run(); abbruch.an(p); p.waitUntilExit(); abbruch.ab(p)
            // von brew gestartete Programme koennen das Rohr offen halten -> nach Abbrechen nicht darauf warten
            while gelesen.wait(timeout: .now() + 0.2) == .timedOut { if abbruch.abgebrochen { break } }
        }
        try abbruch.pruefe()
        let noch = pruefeWerkzeuge().filter { !$0.vorhanden }.map { $0.name }
        if !noch.isEmpty {
            throw VTFehler("Installation unvollständig (fehlt noch: \(noch.joined(separator: ", ")))",
                           anzeige: "Installation unvollständig (es fehlt noch: \(noch.joined(separator: ", ")))", art: .werkzeug,
                           programm: "brew", details: puffer.letzte())
        }
        // brew meldet auch dann einen Fehler, wenn nur eine Nebensache scheitert. Entscheidend ist, ob die Werkzeuge starten.
        try await startPruefen(abbruch, puffer.letzte())
        zeile(String(localized: "Alle Werkzeuge sind da."))
    }

    /// Fehler, wenn ein vorhandenes Werkzeug nicht startet
    static func startPruefen(_ abbruch: Abbruch, _ details: String?) async throws {
        let kaputt = try await imEigenenFaden { try abbruch.fuer { try werkzeugeOhneStart() } }
        if kaputt.isEmpty { return }
        throw VTFehler("Installiert, startet aber nicht: \(kaputt.joined(separator: ", "))",
                       anzeige: "Installiert, startet aber nicht: \(kaputt.joined(separator: ", "))", art: .werkzeug,
                       programm: "brew", details: details)
    }
}

/// macOS hat das Homebrew-Paket fertig installiert (Quittung; PackageKit schreibt sie nach den Skripten des Pakets)
func homebrewQuittung() -> Bool {
    (try? lauf(["/usr/sbin/pkgutil", "--pkg-info", "sh.brew.homebrew"], pruefen: false))?.status == 0
}

/// Zeilen aus einem Datenstrom zusammensetzen
final class Puffer: @unchecked Sendable {
    private var d = Data()
    private let lock = NSLock()
    private var ende: [String] = []
    /// die letzten Zeilen fuer "Technische Details"
    func letzte() -> String { lock.lock(); defer { lock.unlock() }; return ende.joined(separator: "\n") }
    func zeilen(_ neu: Data) -> [String] {
        lock.lock(); defer { lock.unlock() }
        d.append(neu)
        var erg: [String] = []
        while let nl = d.firstIndex(of: 0x0A) {
            erg.append(String(decoding: d[d.startIndex..<nl], as: UTF8.self))
            d.removeSubrange(d.startIndex...nl)
        }
        ende = Array((ende + erg.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }).suffix(25))
        return erg
    }
}
