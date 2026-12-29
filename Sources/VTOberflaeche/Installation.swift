// Fehlende Werkzeuge nachinstallieren.
// Homebrew fehlt -> offizielles Homebrew.pkg (Developer ID, von Apple notarisiert; am 07.12. geprueft) laden, Signatur
// pruefen, oeffnen (macOS-Installer fragt einmal nach dem Passwort), warten bis er fertig ist. Danach brew install.
import Foundation
import AppKit
import VTCore

enum Installation {
    typealias Meldung = @Sendable (String) -> Void
    static let pkgURL = URL(string: "https://github.com/Homebrew/brew/releases/latest/download/Homebrew.pkg")!

    /// `abbruch`: Beenden der App bricht die Installation ab (brew wird beendet, das Warten auf den Installer endet)
    static func ausfuehren(abbruch: Abbruch, zeile: @escaping Meldung) async throws {
        var gefunden = Testschalter.wert("KEIN_BREW") == "1" ? nil : findeBrew()
        if gefunden == nil { gefunden = try await homebrewInstallieren(abbruch, zeile) }
        guard let brew = gefunden else { return }   // Test: nur geladen und geprueft
        Werkzeuge.suchpfadErgaenzen(brew)
        let fehlt = fehlendeFormeln()
        if fehlt.isEmpty { try await startPruefen(abbruch, nil); return }
        zeile(String(localized: "Installiere per Homebrew: \(fehlt.joined(separator: ", ")) …"))
        let letzte = try await formelnInstallieren(brew, fehlt, abbruch, zeile)
        try abbruch.pruefe()
        let noch = pruefeWerkzeuge().filter { !$0.vorhanden }.map { $0.name }
        if !noch.isEmpty {
            throw VTFehler("Installation unvollständig (fehlt noch: \(noch.joined(separator: ", ")))",
                           anzeige: "Installation unvollständig (es fehlt noch: \(noch.joined(separator: ", ")))", art: .werkzeug,
                           programm: "brew", details: letzte)
        }
        // brew meldet auch dann einen Fehler, wenn nur eine Nebensache scheitert. Entscheidend ist, ob die Werkzeuge starten.
        try await startPruefen(abbruch, letzte)
        zeile(String(localized: "Alle Werkzeuge sind da."))
    }

    // --- Homebrew ----------------------------------------------------------------------------------------------

    /// Pfad von brew; nil nur mit dem Testschalter NUR_PKG_PRUEFEN (geladen und geprueft, nicht geoeffnet)
    private static func homebrewInstallieren(_ abbruch: Abbruch, _ zeile: Meldung) async throws -> String? {
        zeile(String(localized: "Lade den offiziellen Homebrew-Installer …"))
        let pkg = try await paketLaden()
        if Testschalter.wert("NUR_PKG_PRUEFEN") == "1" {
            try? FileManager.default.removeItem(at: pkg)
            zeile("TEST: Homebrew.pkg geladen und Signatur geprüft (notarisiert) - nicht geöffnet")
            return nil
        }
        zeile(String(localized: "Installer geöffnet: bitte im Installationsfenster durchklicken, der Mac fragt einmal nach deinem Passwort."))
        let installer = try await NSWorkspace.shared.open(pkg, configuration: NSWorkspace.OpenConfiguration())
        let brew = try await aufInstallerWarten(installer, abbruch)
        // nach einem Abbruch der App bleibt das Paket liegen: der Installer kann noch offen sein und braucht es
        try? FileManager.default.removeItem(at: pkg)
        guard let brew = brew else {
            throw VTFehler("Homebrew-Installer geschlossen, bevor Homebrew installiert war",
                           anzeige: "Der Homebrew-Installer wurde geschlossen, bevor Homebrew installiert war.", art: .werkzeug)
        }
        zeile(String(localized: "Homebrew ist installiert."))
        return brew
    }

    /// laden und die Signatur von Apple pruefen
    private static func paketLaden() async throws -> URL {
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
        return pkg
    }

    /// Warten ohne eigene Zeitgrenze, jede Sekunde nachsehen. Fertig ist Homebrew erst mit der Quittung von macOS: die Datei
    /// brew liegt schon da, waehrend das Skript des Pakets noch arbeitet (bis 1.4.4 ging es dann zu frueh weiter). Wird der
    /// Installer geschlossen, ohne dass Homebrew da ist, endet das Warten mit nil (bis 1.4.4 wartete die App fuer immer).
    private static func aufInstallerWarten(_ installer: NSRunningApplication, _ abbruch: Abbruch) async throws -> String? {
        while true {
            try abbruch.pruefe()
            let geschlossen = installer.isTerminated   // vor der Suche nach brew abfragen, sonst Luecke dazwischen
            if let b = findeBrew(), geschlossen || homebrewQuittung() { return b }
            if geschlossen { return nil }
            try await Task.sleep(for: .seconds(1))
        }
    }

    /// macOS hat das Homebrew-Paket fertig installiert (Quittung; PackageKit schreibt sie nach den Skripten des Pakets)
    private static func homebrewQuittung() -> Bool {
        (try? lauf(["/usr/sbin/pkgutil", "--pkg-info", "sh.brew.homebrew"], pruefen: false))?.status == 0
    }

    // --- Werkzeuge ---------------------------------------------------------------------------------------------

    /// brew install; Rueckgabe: die letzten Zeilen (fuer "Technische Details")
    private static func formelnInstallieren(_ brew: String, _ formeln: [String], _ abbruch: Abbruch, _ zeile: @escaping Meldung) async throws -> String {
        let p = try brewInstall(brew, formeln)
        let rohr = Pipe()
        p.standardOutput = rohr; p.standardError = rohr
        let zeilen = Zeilenleser(), letzte = Geschuetzt<[String]>([])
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
        return letzte.wert.joined(separator: "\n")
    }

    /// Fehler, wenn ein vorhandenes Werkzeug nicht startet
    private static func startPruefen(_ abbruch: Abbruch, _ details: String?) async throws {
        let kaputt = try await imEigenenFaden { try abbruch.fuer { try werkzeugeOhneStart() } }
        if kaputt.isEmpty { return }
        throw VTFehler("Installiert, startet aber nicht: \(kaputt.joined(separator: ", "))",
                       anzeige: "Installiert, startet aber nicht: \(kaputt.joined(separator: ", "))", art: .werkzeug,
                       programm: "brew", details: details)
    }
}
