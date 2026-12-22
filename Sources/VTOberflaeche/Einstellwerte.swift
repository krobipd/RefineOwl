// Einstellungen, die zum Mac und nicht zum einzelnen Film gehoeren: Sprachen, Dateiname, Ordner fuer Zwischendateien, Quelle danach.
// Gespeichert in den Einstellungen von macOS (UserDefaults).
import Foundation
import AppKit
import VTCore

public struct Einstellwerte: Equatable, Sendable {
    /// gewuenschte Sprachen (zwei Buchstaben), die liebste zuerst
    public var sprachen: [String]
    /// Film ohne Ton in diesen Sprachen: Standard-Tonspur der Datei nehmen (sonst ablehnen)
    public var sonstStandard = false
    /// Dateiname: <Film><zusatz>.mkv
    public var zusatz = Einstellwerte.standardZusatz
    /// frueher benutzte Zusaetze - beim Einlesen von Ordnern werden eigene Ergebnisse daran erkannt
    public var fruehereZusaetze: [String] = []
    /// Ordner fuer Zwischendateien (nil = Temp-Ordner von macOS auf der internen SSD)
    public var zwischenordner: String?
    /// Quelle nach bestandener Pruefung und Verschieben in den Papierkorb
    public var quelleInPapierkorb = false

    public static let standardZusatz = "_refined"
    /// Sprachen, die die App zur Auswahl anbietet (haeufige Film-Sprachen; Namen kommen von macOS)
    public static let auswahl = ["ar", "bg", "bn", "bs", "ca", "cs", "da", "de", "el", "en", "es", "et", "eu", "fa", "fi", "fr", "gl", "he", "hi", "hr", "hu", "hy", "id",
                                 "is", "it", "ja", "ka", "kk", "ko", "lt", "lv", "mk", "ml", "mr", "ms", "nl", "no", "pa", "pl", "pt", "ro", "ru", "sk", "sl", "sq", "sr",
                                 "sv", "sw", "ta", "te", "th", "tl", "tr", "uk", "ur", "vi", "zh"]

    /// Sprache des Mac (erster Start)
    static var systemSprache: String { sprachCode(Locale.Language(identifier: Locale.preferredLanguages.first ?? "en").languageCode?.identifier ?? "en") }

    static func laden() -> Einstellwerte {
        let d = UserDefaults.standard
        var w = Einstellwerte(sprachen: (d.stringArray(forKey: "sprachen") ?? []).filter { !$0.isEmpty })
        if w.sprachen.isEmpty { w.sprachen = [systemSprache] }
        w.sonstStandard = d.bool(forKey: "sonstStandard")
        w.zusatz = d.string(forKey: "zusatz") ?? standardZusatz
        w.fruehereZusaetze = d.stringArray(forKey: "fruehereZusaetze") ?? []
        w.zwischenordner = d.string(forKey: "zwischenordner")
        w.quelleInPapierkorb = d.bool(forKey: "quelleInPapierkorb")
        return w
    }
    func sichern() {
        let d = UserDefaults.standard
        d.set(sprachen, forKey: "sprachen"); d.set(sonstStandard, forKey: "sonstStandard"); d.set(zusatz, forKey: "zusatz")
        d.set(fruehereZusaetze, forKey: "fruehereZusaetze"); d.set(zwischenordner, forKey: "zwischenordner"); d.set(quelleInPapierkorb, forKey: "quelleInPapierkorb")
    }

    /// Zusatz ohne Zeichen, die in Dateinamen nicht gehen
    public static func bereinigt(_ t: String) -> String {
        String(t.filter { !"/:\\\0\n\r\t".contains($0) }.prefix(40))
    }

    /// Ist das ein fertiger Film dieser App? (erkannt am Zusatz; bei leerem Zusatz nicht moeglich)
    func istErgebnis(_ name: String) -> Bool {
        let basis = (name as NSString).deletingPathExtension.lowercased()
        return (name as NSString).pathExtension.lowercased() == "mkv" && ([zusatz] + fruehereZusaetze).contains { !$0.isEmpty && basis.hasSuffix($0.lowercased()) }
    }
}

public extension AppModell {
    /// Zusatz aendern: der bisherige bleibt gemerkt, damit fertige Filme in Ordnern weiter erkannt werden
    func zusatzSetzen(_ t: String) {
        let neu = Einstellwerte.bereinigt(t)
        guard neu != werte.zusatz else { return }
        var w = werte
        if !w.zusatz.isEmpty && !w.fruehereZusaetze.contains(w.zusatz) { w.fruehereZusaetze.append(w.zusatz) }
        w.fruehereZusaetze.removeAll { $0 == neu }
        w.zusatz = neu
        werte = w
    }

    /// Ordner fuer Zwischendateien waehlen (nicht waehrend des Kodierens). Ungeeignete Laufwerke lehnt die App gleich ab.
    func zwischenordnerWaehlen() {
        let p = NSOpenPanel()
        p.canChooseFiles = false; p.canChooseDirectories = true; p.canCreateDirectories = true
        p.prompt = String(localized: "Wählen"); p.message = String(localized: "Laufwerk oder Ordner für Zwischendateien")
        guard p.runModal() == .OK, let u = p.url else { return }
        zwischenordnerSetzen(u.path)
    }
    func zwischenordnerSetzen(_ pfad: String?) {
        guard zustand != .kodiere else { return }
        guard let o = pfad else { werte.zwischenordner = nil; return }
        Task { @MainActor [weak self] in
            let (problem, netz) = (try? await imEigenenFaden { () -> (ZielProblem?, Bool) in
                (try ZielProblem.pruefe(ordner: o, bytes: 5_000_000_000, abbruch: Abbruch()), Speicher.von(o)?.art == .netz)
            }) ?? (.nichtErreichbar, false)
            guard let self = self else { return }
            // im Netz liefe das Kodieren im Tempo der Leitung, und reisst sie ab, ist alles weg
            if netz { self.einstellungsMeldung = String(localized: "Zwischendateien brauchen ein Laufwerk, das direkt am Mac hängt. Netzlaufwerke gehen nicht."); return }
            switch problem {
            case .schreibgeschuetzt?: self.einstellungsMeldung = String(localized: "Dieser Ordner ist schreibgeschützt.")
            case .zuGrossFuerFat32?: self.einstellungsMeldung = String(localized: "Dieses Laufwerk ist mit FAT32 formatiert. Zwischendateien sind größer als 4 GB und passen dort nicht.")
            case .nichtErreichbar?: self.einstellungsMeldung = String(localized: "Dieser Ordner ist nicht erreichbar.")
            case .voll?, nil: self.werte.zwischenordner = o   // Platz wird vor jedem Film mit den echten Zahlen geprueft
            }
        }
    }

    /// Quelle eines fertigen Films in den Papierkorb (Einstellung). Nie, wenn Ergebnis und Quelle dieselbe Datei sind; endgueltig geloescht
    /// wird nie - hat das Laufwerk keinen Papierkorb, bleibt die Quelle liegen und die Zeile sagt es.
    func quelleWegraeumen(_ e: Eintrag) {
        guard werte.quelleInPapierkorb, let z = e.ergebnisZiel else { return }
        let q = e.quelle, k = e.kodierer
        Task { @MainActor [weak self] in
            let (blieb, text) = (try? await imEigenenFaden { () -> (Bool, String) in
                if AppModell.dieselbeDatei(q, z) { return (false, "Das Ergebnis hat die Quelle ersetzt") }
                do { try FileManager.default.trashItem(at: q, resultingItemURL: nil); return (false, "Quelle in den Papierkorb gelegt") }
                catch { return (true, "Quelle bleibt liegen, der Papierkorb nimmt sie nicht: \(error.localizedDescription)") }
            }) ?? (true, "Quelle bleibt liegen")
            k?.protokoll.log(text)
            e.quelleBlieb = blieb
            self?.speichern()
        }
    }
    nonisolated static func dieselbeDatei(_ a: URL, _ b: URL) -> Bool {
        if a.standardizedFileURL.path == b.standardizedFileURL.path { return true }
        let k: Set<URLResourceKey> = [.fileResourceIdentifierKey]
        guard let x = try? a.resourceValues(forKeys: k).fileResourceIdentifier, let y = try? b.resourceValues(forKeys: k).fileResourceIdentifier else { return false }
        return x.isEqual(y)
    }
}
