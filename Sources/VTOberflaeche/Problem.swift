// Probleme eines Films (klare Meldung statt nur eines Protokolls). Jede Meldung ist gleich aufgebaut: was passiert ist
// (Schritt), warum (Klartext), was erhalten ist, was zu tun ist - dazu die passenden Knoepfe. "Fortsetzen" = der abgebrochene
// Schritt laeuft noch einmal mit allem, was schon fertig ist; "Von vorn beginnen" = neu einlesen (nicht
// "Weiter", das klingt nach naechstem Schritt).
import Foundation
import AppKit
import VTCore

public struct Problem: Equatable, Codable {
    public var art: FehlerArt
    public var schritt: Schritt?
    public var titel: String             // Kurzzeile (Listenzeile, Mitteilung)
    public var warum: String             // Klartext
    public var erhalten: String          // was erhalten ist ("" = nichts zu sagen)
    public var tun: String               // was zu tun ist
    public var technik: String           // deutscher Protokolltext + letzte Meldungen des Programms
    public var lokal: String?            // fertiger, gepruefter Film im Ordner "RefineOwl" (Filme-Ordner)
    public var speicher: String?         // Name des betroffenen Speichers (Quelle bzw. Ziel)
    public var speicherKennung: String?  // Kennung dieses Speichers (alle Filme eines Speichers zusammen fortsetzen)
    public var fortsetzbar: Bool
    public var arbeitSekunden: Double?   // Arbeitszeit bis hierher (fertige Datei: Dauer nach dem Verschieben)

    public init(art: FehlerArt, schritt: Schritt? = nil, titel: String, warum: String = "", erhalten: String = "", tun: String = "",
                technik: String = "", lokal: String? = nil, speicher: String? = nil, speicherKennung: String? = nil, fortsetzbar: Bool = false,
                arbeitSekunden: Double? = nil) {
        self.art = art; self.schritt = schritt; self.titel = titel; self.warum = warum; self.erhalten = erhalten; self.tun = tun
        self.technik = technik; self.lokal = lokal; self.speicher = speicher; self.speicherKennung = speicherKennung
        self.fortsetzbar = fortsetzbar; self.arbeitSekunden = arbeitSekunden
    }
}

/// Frage bei vorhandener Zieldatei (Meldung und Hinweis vor dem Start); Antwort ueber die Knoepfe Ersetzen / Beide behalten /
/// Abbrechen (Woerter wie im Finder)
public func zielFrage(_ name: String) -> String { String(localized: "„\(name)“ gibt es am Ziel schon.") }

/// Texte zum Platzmangel: "auf dem Mac" bzw. auf dem Laufwerk, das in den Einstellungen fuer Zwischendateien gewaehlt ist
enum PlatzText {
    static var laufwerk: String? {
        guard let p = UserDefaults.standard.string(forKey: "zwischenordner"), p.hasPrefix("/Volumes/") else { return nil }
        return p.split(separator: "/").dropFirst().first.map(String.init)
    }
    static var titel: String { laufwerk.map { String(localized: "Zu wenig Platz auf „\($0)“") } ?? String(localized: "Zu wenig Platz auf dem Mac") }
    static var fortsetzen: String { laufwerk.map { String(localized: "Platz auf „\($0)“ schaffen, dann Fortsetzen.") } ?? String(localized: "Platz auf dem Mac schaffen, dann Fortsetzen.") }
    static var vonVorn: String { laufwerk.map { String(localized: "Platz auf „\($0)“ schaffen, dann von vorn beginnen.") } ?? String(localized: "Platz auf dem Mac schaffen, dann von vorn beginnen.") }
}

/// Was nach einem Fehler erhalten ist (bestimmt "Fortsetzen")
enum Erhalten: Equatable { case nichts, einlesenWiederholbar, eingelesen, kodiert, fertigeDatei(String) }

extension Problem {
    /// einfache Meldung ohne Fehlerobjekt (z. B. uebersprungen, Platz)
    static func einfach(_ art: FehlerArt, titel: String, warum: String = "", tun: String = "", fortsetzbar: Bool = false, erhalten: String = "") -> Problem {
        Problem(art: art, titel: titel, warum: warum, erhalten: erhalten, tun: tun, fortsetzbar: fortsetzbar)
    }

    /// Meldung aus einem Fehler. `speicher`: Name des betroffenen Speichers (Quelle bzw. Ziel), sonst der Ordnername.
    /// `ziel`: Zieldatei (fuer die Frage bei vorhandener Zieldatei). `zielSeite`: der Speicher ist das Ziel (Titel "Zielordner …"
    /// statt "Quelle …" - bis 1.3.2 hing das nur am Schritt Verschieben)
    static func aus(_ f: VTFehler, erhalten: Erhalten, speicher: String?, arbeitSekunden: Double? = nil, ziel: String? = nil,
                    zielSeite: Bool? = nil) -> Problem {
        let s = f.schritt, sn = s.map(schrittName) ?? "", ort = speicher ?? "?"
        let (titel, warum, tun) = lage(f, sn, ort: ort, amZiel: zielSeite ?? (s == .verschieben), ziel: ziel)
        var technik: [String] = []
        if let s = s { technik.append("Schritt: \(s.protokollName)") }
        technik.append(f.text)
        if let d = f.details?.trimmingCharacters(in: .whitespacesAndNewlines), !d.isEmpty { technik.append(d) }
        var lokal: String?
        if case .fertigeDatei(let p) = erhalten { lokal = p }
        return Problem(art: f.art, schritt: s, titel: titel, warum: warum, erhalten: erhaltenText(erhalten, f, sn),
                       tun: (erhalten == .nichts ? tunOhneZwischenstand(f, ort) : nil) ?? tun,
                       technik: technik.joined(separator: "\n"), lokal: lokal, speicher: speicher, fortsetzbar: erhalten != .nichts,
                       arbeitSekunden: arbeitSekunden)
    }

    /// Was ist passiert, warum, was hilft
    private static func lage(_ f: VTFehler, _ sn: String, ort: String, amZiel: Bool, ziel: String?) -> (titel: String, warum: String, tun: String) {
        let anzeige = f.anzeige.map { String(localized: $0) }
        var titel = "", warum = "", tun = ""
        switch f.art {
        case .nichtErreichbar:
            titel = amZiel ? String(localized: "Zielordner nicht erreichbar") : String(localized: "Quelle nicht erreichbar")
            warum = String(localized: "„\(ort)“ war nicht erreichbar – abgezogen, getrennt oder ausgeschaltet.")
            tun = String(localized: "Sobald „\(ort)“ wieder erreichbar ist: Fortsetzen.")
        case .keinZugriff:
            titel = String(localized: "macOS erlaubt das Lesen dieser Datei nicht")
            warum = String(localized: "Der App fehlt die Berechtigung für diese Datei oder ihren Ordner.")
            tun = String(localized: "In den Systemeinstellungen unter „Datenschutz & Sicherheit“ > „Dateien & Ordner“ den Zugriff erlauben, dann erneut analysieren.")
        case .haengt:
            titel = amZiel ? String(localized: "Zielordner antwortet nicht") : String(localized: "Quelle antwortet nicht")
            warum = String(localized: "„\(ort)“ hat beim Schritt „\(sn)“ nicht mehr geantwortet.")
            tun = String(localized: "Sobald „\(ort)“ wieder antwortet: Fortsetzen.")
        case .platzMac:
            titel = PlatzText.titel
            warum = anzeige ?? ""   // ohne eigenen Text sagt der Titel alles (der deutsche Protokolltext steht unter Technische Details)
            tun = PlatzText.fortsetzen
        case .zwischenWeg:
            titel = String(localized: "Zwischendateien nicht erreichbar")
            warum = String(localized: "Das Laufwerk für die Zwischendateien ist nicht mehr da.")
            tun = String(localized: "Laufwerk wieder anschließen, dann von vorn beginnen.")
        case .zielUngeeignet:
            titel = String(localized: "Zielordner ungeeignet")
            warum = f.fat32 ? String(localized: "„\(ort)“ ist mit FAT32 formatiert und kann keine Dateien über 4 GB speichern.")
                : String(localized: "„\(ort)“ ist schreibgeschützt.")
            tun = String(localized: "Einen anderen Zielordner wählen, dann Fortsetzen.")
        case .zielVoll:
            titel = String(localized: "Zielordner voll")
            warum = String(localized: "Auf „\(ort)“ ist nicht genug Platz für den Film.")
            tun = String(localized: "Am Ziel Platz schaffen oder einen anderen Zielordner wählen, dann Fortsetzen.")
        case .zielVorhanden:
            // fragen - Ersetzen, Beide behalten (anderer Name) oder Abbrechen; die Knoepfe sind die Antwort
            titel = String(localized: "Zieldatei gibt es schon")
            warum = ziel.map { zielFrage(($0 as NSString).lastPathComponent) } ?? (anzeige ?? f.text)
            tun = ""
        case .programm:
            let prog = f.programm ?? "?"
            titel = String(localized: "\(prog) ist beim Schritt „\(sn)“ abgebrochen")
            warum = String(localized: "Das Programm \(prog) hat mit einem Fehler aufgehört. Seine letzten Meldungen stehen unter „Technische Details“.")
            tun = String(localized: "Fortsetzen versucht den Schritt noch einmal.")
        case .pruefung:
            titel = String(localized: "Die Prüfung hat eine Abweichung gefunden")
            warum = String(localized: "Das Ergebnis wäre fehlerhaft und wird deshalb nicht verwendet.")
            tun = String(localized: "Von vorn beginnen.")
        case .quelleUngeeignet, .tonSprache:
            let a = anzeige ?? f.text
            let erste = a.split(separator: "\n").first.map(String.init) ?? a
            titel = erste.last.map { ":：".contains($0) } == true ? String(erste.dropLast()) : erste
            warum = a
            tun = f.art == .tonSprache ? String(localized: "In den Einstellungen unter „Allgemein“ die Sprachen ergänzen oder die Standard-Tonspur erlauben.")
                : String(localized: "Diese Quelle kann RefineOwl nicht verarbeiten.")
        case .werkzeug:
            titel = anzeige ?? String(localized: "Werkzeug fehlt")
            warum = anzeige ?? f.text
            tun = String(localized: "Die App neu starten, sie bietet die Installation dann an.")
        case .abgebrochen:
            // Abbrechen beim Verschieben: der fertige Film liegt in "nicht verschoben"
            titel = String(localized: "\("RefineOwl") ist beim Schritt „\(sn)“ abgebrochen")
            tun = String(localized: "Fortsetzen versucht den Schritt noch einmal.")
        case .intern:
            titel = sn.isEmpty ? String(localized: "Unerwarteter Fehler") : String(localized: "Unerwarteter Fehler beim Schritt „\(sn)“")
            warum = String(localized: "Ein Programm hat etwas Unerwartetes geliefert. Einzelheiten stehen unter „Technische Details“.")
            tun = String(localized: "Fortsetzen versucht den Schritt noch einmal.")
        }
        return (titel, warum, tun)
    }

    /// Was von der bisherigen Arbeit noch da ist
    private static func erhaltenText(_ erhalten: Erhalten, _ f: VTFehler, _ sn: String) -> String {
        switch erhalten {
        case .nichts:
            guard let s = f.schritt, s != .analyse, ![.quelleUngeeignet, .tonSprache, .zielVorhanden].contains(f.art) else { return "" }
            return String(localized: "Nichts – der Film muss von vorn beginnen.")
        case .einlesenWiederholbar: return String(localized: "Noch nichts – Fortsetzen liest den Film neu ein.")
        case .eingelesen: return String(localized: "Der eingelesene Film ist noch da. Fortsetzen macht beim Schritt „\(sn)“ weiter.")
        case .kodiert: return String(localized: "Das kodierte Video ist noch da. Fortsetzen macht beim Schritt „\(sn)“ weiter.")
        case .fertigeDatei: return String(localized: "Der fertige Film, alle Prüfungen bestanden. Er liegt im Ordner „RefineOwl“ in deinem Filme-Ordner.")
        }
    }

    /// Fortsetzen geht nicht: was stattdessen hilft (nil = wie in `lage`)
    private static func tunOhneZwischenstand(_ f: VTFehler, _ ort: String) -> String? {
        if f.schritt == .analyse {
            return [.nichtErreichbar, .haengt, .programm, .intern].contains(f.art) ? String(localized: "Erneut analysieren.") : nil
        }
        switch f.art {
        case .nichtErreichbar, .haengt: return String(localized: "Sobald „\(ort)“ wieder erreichbar ist: Von vorn beginnen.")
        case .platzMac: return PlatzText.vonVorn
        case .programm, .intern: return String(localized: "Von vorn beginnen.")
        default: return nil
        }
    }
}
