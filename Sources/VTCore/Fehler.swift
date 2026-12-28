// Fehler: Art, Text und Einteilung der Speicherfehler von macOS.
import Foundation

/// Art eines Fehlers - danach richten sich Meldung und Knoepfe der App: in jedem Schritt eine klare
/// Fehlermeldung und, wo es geht, Fortsetzen oder Neubeginn.
public enum FehlerArt: String, Codable, Sendable {
    case nichtErreichbar    // Speicher von Quelle oder Ziel weg (abgezogen, Freigabe getrennt)
    case keinZugriff        // macOS erlaubt das Lesen der Quelle nicht (Dateirechte, Datenschutz-Freigabe)
    case haengt             // Zugriff steht still (kein Fortschritt), z. B. Freigabe ohne Antwort
    case platzMac           // zu wenig Platz fuer die Zwischendateien auf dem Mac
    case zwischenWeg        // Laufwerk der Zwischendateien nicht mehr da
    case zielUngeeignet     // Ziel schreibgeschuetzt oder Datei zu gross fuer das Dateisystem (FAT32)
    case zielVoll           // auf dem Ziel ist zu wenig Platz
    case zielVorhanden      // Zieldatei gibt es schon
    case programm           // ein Werkzeug (ffmpeg, mkvmerge, dovi_tool, hdr10plus_tool, vtenc) bricht mit Fehlercode ab
    case pruefung           // die Pruefung findet eine Abweichung - das Ergebnis waere fehlerhaft
    case quelleUngeeignet   // Format, Zeilensprung, Dolby Vision Profil 5 ...
    case tonSprache         // keine Tonspur in den gewaehlten Sprachen
    case werkzeug           // ein Werkzeug fehlt
    case intern             // unerwartete Daten
    case abgebrochen        // vom Benutzer (oder beim Verwerfen) abgebrochen
}

/// Fehler: `text` (deutsch) geht ins Protokoll; `anzeige` ist der uebersetzbare Text fuer die App (Bundle der App,
/// String-Katalog). `art` bestimmt Meldung und Knoepfe, `schritt` wo es passiert ist, `programm`/`details` die letzten
/// Meldungen des Werkzeugs. `protokolliert`: die FEHLER-Zeile steht schon im Protokoll (nicht doppelt schreiben).
public struct VTFehler: Error, CustomStringConvertible {
    public let text: String
    public let anzeige: String.LocalizationValue?
    public var art: FehlerArt
    public var schritt: Schritt?
    public var programm: String?
    public var details: String?
    public var protokolliert = false
    /// Ziel ist FAT32 und die Datei zu gross (eigenes Feld - bis 1.3.2 suchte die Meldung "FAT32" im Protokolltext)
    public var fat32 = false
    public init(_ text: String, anzeige: String.LocalizationValue? = nil, art: FehlerArt = .intern, programm: String? = nil,
                details: String? = nil) {
        self.text = text; self.anzeige = anzeige; self.art = art; self.programm = programm; self.details = details
    }
    public var description: String { text }
    /// beliebiger Fehler als VTFehler (Foundation-Fehler z. B. beim Anlegen von Ordnern)
    public static func aus(_ e: Error) -> VTFehler {
        if let f = e as? VTFehler { return f }
        return VTFehler("\(e.localizedDescription)", art: .intern, details: "\(e)")
    }
}

/// Speicherfehler, wie macOS sie meldet (Fehlerbehandlung wie macOS sie vorsieht, keine eigenen
/// Zeitgrenzen). EINE Tabelle fuer beides: Fehlercodes eigener Dateizugriffe und den Text, den macOS zu diesen Codes liefert
/// (strerror) - genau diesen Text geben ffmpeg und ffprobe aus. Die Texte kommen von macOS, keiner steht fest im Code.
public enum Speicherfehler {
    static let nichtErreichbar: [Int32] = [ENXIO, EIO, ENOENT, ENOTCONN, EHOSTDOWN, EHOSTUNREACH, ENETDOWN, ENETUNREACH, ESTALE]
    static let antwortetNicht: [Int32] = [ETIMEDOUT]
    /// Art zu einem Fehlercode von macOS (nil = kein Speicherfehler)
    public static func art(code: Int32) -> FehlerArt? {
        if antwortetNicht.contains(code) { return .haengt }
        if nichtErreichbar.contains(code) { return .nichtErreichbar }
        return nil
    }
    /// Art zu einer Programmausgabe: enthaelt sie den macOS-Text eines dieser Codes?
    public static func art(text: String) -> FehlerArt? {
        for c in antwortetNicht + nichtErreichbar where text.contains(String(cString: strerror(c))) { return art(code: c) }
        return nil
    }
    /// Programmausgabe mit dem macOS-Text zu ENOSPC: die Platte der Zwischendateien ist voll (die Programme schreiben nur dorthin)
    public static func platzVoll(text: String) -> Bool { text.contains(String(cString: strerror(ENOSPC))) }
}
