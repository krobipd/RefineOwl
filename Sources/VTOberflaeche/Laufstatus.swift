// Fortschritt eines Films und die Liste seiner Schritte.
import Foundation
import VTCore

/// Fortschritt eines Laufs fuer die Statusanzeige.
public struct Laufstatus {
    public var schritte: [(Schritt, String)] = []   // nur was bei diesem Film wirklich passiert
    public var schritt: Schritt?
    public var schrittAnteil = 0.0
    public var schrittStart: [Schritt: Date] = [:]
    public var schrittDauer: [Schritt: Double] = [:]
    public var bilder = 0, gesamt = 0
    public var fps = 0.0
    public var abschnitte = 0                    // gleichzeitige Abschnitte (gemessen bzw. gemerkt)
    public var tempoSekunden = 0.0               // geschaetzte Dauer der einmaligen Tempo-Messung (0 = schon gemessen)
    public var start = Date()
    public var jetzt = Date()
    public var fertig = false                    // Film fertig: alle Schritte abgehakt (auch der letzte)
    public var restSekunden: Double?             // im Takt aus der gemessenen Erfahrung berechnet (AppModell.filmRest)
    public var anteil = 0.0                      // Gesamtanteil des Films, steigt nur
    public var abschlussStart: Date?             // Beginn von Teil 3 (Nacharbeit zaehlt herunter)
    public var wartezeit = 0.0                   // Zeit zwischen den Teilen (wartet auf Hardware/Abschluss/Fortsetzen) - zaehlt nicht
    public var pauseSeit: Date?
    public var wartetAufTeil = false             // Teil fertig, naechster Teil noch nicht begonnen (vorbereitet/kodiert): Schritt abgehakt, naechster "wartet"
    public var staerkeText = ""
    public var bildText = ""
    public var dvText = ""
    public var zielText = ""
    public init() {}

    /// Dauer des laufenden Schritts festhalten
    mutating func schrittStoppen() { if let s = schritt, let t = schrittStart[s] { schrittDauer[s] = Date().timeIntervalSince(t) } }
    /// kodierter Anteil des Films
    var kodierAnteil: Double { gesamt > 0 ? Double(bilder) / Double(gesamt) : 0 }
    /// genug kodiert, um aus dem Kodat bisher auf die Endgroesse zu schliessen (und neben dem Kodieren schon den naechsten einzulesen)
    var kodierAnteilTraegt: Bool { kodierAnteil >= 0.03 }

    /// Restzeit in Sekunden - EIN Rechenweg: AppModell.filmRest (aus der gemessenen Erfahrung), gesetzt im Takt und sofort beim
    /// Start eines Films. Bis 1.3.2 gab es hier eine zweite Rechnung, die in der ersten Sekunde jedes Films einen Ersatzwert zeigte.
    public var verbleibend: Double { restSekunden ?? 0 }
    /// Arbeitszeit: ohne die Zeit zwischen den Teilen (wie die Dauer am Ende; bis 1.2.1 zaehlte das Warten mit)
    public var vergangen: Double { max(0, jetzt.timeIntervalSince(start) - wartezeit - (pauseSeit.map { max(0, jetzt.timeIntervalSince($0)) } ?? 0)) }
    public var gesamtAnteil: Double {
        if fertig { return 1 }
        if anteil > 0 { return anteil }
        let v = vergangen, r = verbleibend
        return v + r > 0 ? min(1, v / (v + r)) : 0
    }
    public var fertigUm: Date { jetzt.addingTimeInterval(verbleibend) }
}

/// Schrittliste fuer genau diesen Film
func schrittListe(_ f: Fakten, _ p: Plan, speicher: Speicher?, tempoMessen: Bool) -> [(Schritt, String)] {
    var s: [(Schritt, String)] = []
    // Speicher mit Namen, wenn die Quelle nicht auf diesem Mac liegt (bis 1.2.1: Faustregel "/nas/" oder "/Volumes/" = NAS)
    if let sp = speicher, sp.art != .intern { s.append((.einlesen, String(localized: "Film von „\(sp.name)“ einlesen"))) }
    else { s.append((.einlesen, String(localized: "Film einlesen"))) }
    let dvQuelle = f.dvProfil != 0, h10 = f.hdr10plus
    if dvQuelle || h10 {
        s.append((.sichern, dvQuelle && h10 ? String(localized: "Dolby-Vision- und HDR10+-Daten sichern")
                  : dvQuelle ? String(localized: "Dolby-Vision-Daten sichern") : String(localized: "HDR10+-Daten sichern")))
    }
    // nur beim ersten Film je Chip + macOS; laeuft direkt vor dem Kodieren (Hardware frei, nie neben einem Kodierlauf)
    if tempoMessen { s.append((.tempo, String(localized: "Tempo dieses Macs einmalig messen"))) }
    s.append((.kodieren, p.dvErzeugen != nil ? String(localized: "Entrauschen, kodieren und Helligkeit messen") : String(localized: "Entrauschen und kodieren")))
    if let d = p.dvErzeugen {
        s.append((.dvErzeugen, d == .hdr10plus ? String(localized: "Dolby Vision aus HDR10+ erzeugen") : String(localized: "Dolby Vision aus der Messung erzeugen")))
    }
    let dv = dvQuelle || p.dvErzeugen != nil
    if dv || h10 {
        s.append((.einsetzen, dv && h10 ? String(localized: "Dolby Vision und HDR10+ einsetzen")
                  : dv ? String(localized: "Dolby Vision einsetzen") : String(localized: "HDR10+ einsetzen")))
    }
    // ganze Saetze statt zusammengesetzter Woerter (Satzbau unterscheidet sich je Sprache)
    let ut = !p.untertitel.isEmpty, kap = f.kapitel > 0
    s.append((.zusammensetzen, ut && kap ? String(localized: "Ton, Untertitel und Kapitel einfügen")
              : ut ? String(localized: "Ton und Untertitel einfügen") : kap ? String(localized: "Ton und Kapitel einfügen")
              : String(localized: "Ton einfügen")))
    s.append((.pruefen, String(localized: "Ergebnis prüfen")))
    s.append((.verschieben, String(localized: "In den Zielordner verschieben")))
    return s
}
