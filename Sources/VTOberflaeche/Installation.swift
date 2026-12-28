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
        Werkzeuge.suchpfadErgaenzen(brew!)
        let fehlt = fehlendeFormeln()
        if fehlt.isEmpty { try await startPruefen(abbruch, nil); return }
        zeile(String(localized: "Installiere per Homebrew: \(fehlt.joined(separator: ", ")) …"))
        let p = try brewInstall(brew!, fehlt)
        let rohr = Pipe()
        p.standardOutput = rohr; p.standardError = rohr
        let zeilen = Zeilenleser(), letzte = Geschuetzt<[String]>([])   // letzte: fuer "Technische Details"
        // bis zum Ende des Datenstroms lesen, damit die letzten Zeilen (der Grund eines Fehlers) nicht verloren gehen
        let gelesen = DispatchSemaphore(value: 0)
        rohr.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; gelesen.signal(); return }
            for z in zeilen.dazu(d) where !z.trimmingCharacters(in: .whitespaces).isEmpty { letzte.aendern { $0 = Array(($0 + [z]).suffix(25)) }; zeile(z) }
        }
        try await imEigenenFaden {
            try abbruch.pruefe()
            try p.run(); abbruch.an(p); p.waitUntilExit(); abbruch.ab(p)
            // von brew gestartete Programme koennen das Rohr offen halten -> nach Abbrechen nicht darauf warten
            _ = abbruch.warte(auf: gelesen)
        }
        try abbruch.pruefe()
        let noch = pruefeWerkzeuge().filter { !$0.vorhanden }.map { $0.name }
        if !noch.isEmpty {
            throw VTFehler("Installation unvollständig (fehlt noch: \(noch.joined(separator: ", ")))",
                           anzeige: "Installation unvollständig (es fehlt noch: \(noch.joined(separator: ", ")))", art: .werkzeug,
                           programm: "brew", details: letzte.wert.joined(separator: "\n"))
        }
        // brew meldet auch dann einen Fehler, wenn nur eine Nebensache scheitert. Entscheidend ist, ob die Werkzeuge starten.
        try await startPruefen(abbruch, letzte.wert.joined(separator: "\n"))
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
