// Testschalter (Umgebungsvariablen) - die App selbst setzt keinen.
import Foundation

/// Alle Testschalter an einem Ort (Umgebungsvariablen VT_TEST_<NAME>; bis 1.3.2 an jeder Stelle einzeln gelesen):
///   FEHLER=schritt[:art][,...]  der Schritt scheitert EINMAL je Prozess (Schritt-Namen wie im Enum Schritt, Art wie FehlerArt)
///   HAENGEN=einlesen|verschieben|zielpruefung  einmal einen festhaengenden Zugriff vortaeuschen (Abbrechen wartet nicht)
///   ABBRUCH_VOR_VTENC=1  Abbrechen genau vor dem Start von vtenc
///   HAENGEN_ABFRAGEN=n  n Dateiabfragen haengen bis Programmende (kein Stillstand der Liste)
///   KNAPP=1  die erste Pruefung des Platzwaechters gilt einmal als "zu wenig Platz"
///   PLATZ_GB=n / BODEN_GB=n  so tun, als gaebe es nur n GB fuer Zwischendateien / Platzwaechter-Grenze anheben
///   VERWERFEN=1  einmal Vorab-Eingelesenes verwerfen, sobald der laufende Film zur Haelfte kodiert ist
///   TONVERSATZ_MS=n  Ton im Zwischenstand verschieben (die Pruefung muss anschlagen)
///   OHNE_QUELL_DV=1  Dolby Vision der Quelle ignorieren
///   DATEN=<ordner>  alle Daten (Erfahrung, Tempo, Liste, Protokolle) dorthin statt in die echte Ablage
///   ZUSTAND=<datei>, AUTOSTART=1, EINSTELLUNGEN=1, FORTSETZEN=..  Pruefhilfe der App (ohne Bildschirm)
///   FEHLT=.., KEIN_BREW=1, NUR_PKG_PRUEFEN=1  Installationstest
public enum Testschalter {
    /// Wert eines Testschalters (nil = nicht gesetzt oder leer)
    public static func wert(_ name: String) -> String? {
        guard let w = ProcessInfo.processInfo.environment["VT_TEST_" + name], !w.isEmpty else { return nil }
        return w
    }
    /// Schalter gesetzt und in diesem Prozess noch nicht ausgeloest (danach laeuft alles normal)
    public static func einmal(_ name: String, teil: String = "") -> Bool { wert(name) != nil && erstesMal(name + teil) }
    /// HAENGEN enthaelt diese Stelle und sie ist noch nicht ausgeloest
    static func haengen(_ wo: String) -> Bool {
        (wert("HAENGEN") ?? "").split(separator: ",").contains { $0 == wo } && erstesMal("HAENGEN " + wo)
    }
    private static let ausgeloest = Geschuetzt(Set<String>())
    private static func erstesMal(_ was: String) -> Bool { ausgeloest.aendern { $0.insert(was).inserted } }
    static func pruefe(_ s: Schritt) throws {
        guard let spec = Testschalter.wert("FEHLER") else { return }
        for teil in spec.split(separator: ",") {
            let t = teil.split(separator: ":").map(String.init)
            guard t.first == "\(s)" else { continue }
            guard erstesMal("FEHLER \(s)") else { return }
            let art = t.count > 1 ? (FehlerArt(rawValue: t[1]) ?? .programm) : .programm
            throw VTFehler("TEST: \(s) scheitert absichtlich (VT_TEST_FEHLER, \(art.rawValue))", art: art,
                           programm: art == .programm ? "testprogramm" : nil, details: art == .programm ? "Testprogramm: Fehlercode 1" : nil)
        }
    }
}
