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

/// Name eines Schritts fuer Meldungen (in der Sprache der App)
public func schrittName(_ s: Schritt) -> String {
    switch s {
    case .analyse: return String(localized: "schritt.analyse", defaultValue: "Analyse", comment: "Schritt in Fehlermeldungen")
    case .einlesen: return String(localized: "schritt.einlesen", defaultValue: "Einlesen", comment: "Schritt in Fehlermeldungen")
    case .sichern: return String(localized: "schritt.sichern", defaultValue: "Daten sichern", comment: "Schritt in Fehlermeldungen: Dolby-Vision-/HDR10+-Daten sichern")
    case .tempo: return String(localized: "schritt.tempo", defaultValue: "Tempo-Messung", comment: "Schritt in Fehlermeldungen")
    case .kodieren: return String(localized: "schritt.kodieren", defaultValue: "Kodieren", comment: "Schritt in Fehlermeldungen")
    case .dvErzeugen: return String(localized: "schritt.dvErzeugen", defaultValue: "Dolby Vision erzeugen", comment: "Schritt in Fehlermeldungen")
    case .einsetzen: return String(localized: "schritt.einsetzen", defaultValue: "Einsetzen", comment: "Schritt in Fehlermeldungen: Dolby Vision/HDR10+ einsetzen")
    case .zusammensetzen: return String(localized: "schritt.zusammensetzen", defaultValue: "Zusammensetzen", comment: "Schritt in Fehlermeldungen: MKV zusammensetzen")
    case .pruefen: return String(localized: "schritt.pruefen", defaultValue: "Prüfen", comment: "Schritt in Fehlermeldungen")
    case .verschieben: return String(localized: "schritt.verschieben", defaultValue: "Verschieben", comment: "Schritt in Fehlermeldungen: in den Zielordner verschieben")
    }
}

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
        let s = f.schritt
        let sn = s.map(schrittName) ?? ""
        let ort = speicher ?? "?"
        let anzeige = f.anzeige.map { String(localized: $0) }
        let amZiel = zielSeite ?? (s == .verschieben)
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
        var erhaltenText = "", lokal: String? = nil
        switch erhalten {
        case .nichts:
            if ![.quelleUngeeignet, .tonSprache, .zielVorhanden].contains(f.art) && s != .analyse && s != nil {
                erhaltenText = String(localized: "Nichts – der Film muss von vorn beginnen.")
            }
            if s == .analyse {
                if [.nichtErreichbar, .haengt, .programm, .intern].contains(f.art) { tun = String(localized: "Erneut analysieren.") }
            } else {
                switch f.art {
                case .nichtErreichbar, .haengt: tun = String(localized: "Sobald „\(ort)“ wieder erreichbar ist: Von vorn beginnen.")
                case .platzMac: tun = PlatzText.vonVorn
                case .programm, .intern: tun = String(localized: "Von vorn beginnen.")
                default: break
                }
            }
        case .einlesenWiederholbar:
            erhaltenText = String(localized: "Noch nichts – Fortsetzen liest den Film neu ein.")
        case .eingelesen:
            erhaltenText = String(localized: "Der eingelesene Film ist noch da. Fortsetzen macht beim Schritt „\(sn)“ weiter.")
        case .kodiert:
            erhaltenText = String(localized: "Das kodierte Video ist noch da. Fortsetzen macht beim Schritt „\(sn)“ weiter.")
        case .fertigeDatei(let p):
            lokal = p
            erhaltenText = String(localized: "Der fertige Film, alle Prüfungen bestanden. Er liegt im Ordner „RefineOwl“ in deinem Filme-Ordner.")
        }
        var technik: [String] = []
        if let s = s { technik.append("Schritt: \(s.protokollName)") }
        technik.append(f.text)
        if let d = f.details?.trimmingCharacters(in: .whitespacesAndNewlines), !d.isEmpty { technik.append(d) }
        return Problem(art: f.art, schritt: s, titel: titel, warum: warum, erhalten: erhaltenText, tun: tun,
                       technik: technik.joined(separator: "\n"), lokal: lokal, speicher: speicher, fortsetzbar: erhalten != .nichts,
                       arbeitSekunden: arbeitSekunden)
    }
}

/// Knoepfe einer Problem-Meldung
public enum ProblemAktion: Hashable { case fortsetzen, vonVorn, erneutAnalysieren, zielAendern, imFinder, ausListe, ersetzen, beideBehalten, zielAbbrechen }

extension AppModell {

    /// "Aus der Liste nehmen": bei einem behaltenen Zwischenstand erst fragen (er waere verloren, eventuell Stunden
    /// Arbeit); sonst sofort. Die Frage zeigt die Hauptansicht (entfernenFrage).
    public func entfernenMitFrage(_ e: Eintrag) {
        if e.stand.istProblem, let w = e.arbeit, !w.aufgeraeumt { entfernenFrageID = e.id; return }
        entfernen(e)
    }
    public var entfernenFrageEintrag: Eintrag? { entfernenFrageID.flatMap { id in liste.first { $0.id == id } } }

    /// welche Knoepfe zu diesem Problem passen (Reihenfolge = Anzeige)
    public func aktionen(_ e: Eintrag) -> [ProblemAktion] {
        guard let p = e.stand.problem else { return [] }
        if p.art == .zielVorhanden {   // fragen statt nur melden; Abbrechen schliesst nur die Frage
            return [.ersetzen, .beideBehalten] + (p.lokal != nil ? [.imFinder] : []) + [.ausListe, .zielAbbrechen]
        }
        var a: [ProblemAktion] = []
        if p.fortsetzbar { a.append(.fortsetzen) }
        if p.schritt == .analyse && ![.quelleUngeeignet, .tonSprache].contains(p.art) { a.append(.erneutAnalysieren) }
        if [.zielUngeeignet, .zielVoll, .zielVorhanden].contains(p.art) { a.append(.zielAendern) }
        // Von vorn: nicht bei Analyse/ungeeigneter Quelle/fertiger Datei; nicht, wenn es dasselbe waere wie Fortsetzen
        let vonVorn = p.schritt != .analyse && ![.quelleUngeeignet, .tonSprache].contains(p.art) && p.art != .werkzeug && p.lokal == nil
            && (!p.fortsetzbar || e.arbeit != nil)
        if vonVorn { a.append(.vonVorn) }
        if p.lokal != nil { a.append(.imFinder) }
        a.append(.ausListe)
        return a
    }

    public func ausfuehren(_ a: ProblemAktion, _ e: Eintrag) {
        switch a {
        case .fortsetzen: fortsetzen(e)
        case .vonVorn: vonVorn(e)
        case .erneutAnalysieren: erneutAnalysieren(e)
        case .zielAendern: zielWaehlen()
        case .imFinder: if let l = e.stand.problem?.lokal { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: l, isDirectory: false)]) }
        case .ausListe: problemBlattID = nil; entfernenMitFrage(e)
        // Abbrechen = wie ueberall auf dem Mac: nichts passiert, nur die Frage geht zu (bis 1.3.2 nahm es den Film aus der Liste)
        case .zielAbbrechen: problemBlattID = nil; e.zielFrageAus = true
        case .ersetzen: zielErsetzen(e)
        case .beideBehalten: zielBeideBehalten(e)
        }
    }

    /// "Ersetzen": die vorhandene Zieldatei wird durch den neuen Film ersetzt
    public func zielErsetzen(_ e: Eintrag) {
        e.zielErsetzen = true; e.zielName = nil
        zielEntschieden(e)
    }

    /// "Beide behalten": der neue Film bekommt den naechsten freien Namen wie im Finder ("… 2.mkv"), die alte Datei bleibt
    public func zielBeideBehalten(_ e: Eintrag) {
        let z = zielDatei(e)
        let ordner = z.deletingLastPathComponent().path, name = z.lastPathComponent
        Task { @MainActor [weak self] in
            guard let frei = try? await imEigenenFaden({ warteAuf(Abbruch(), { Platz.freierName(ordner, name) }) }) ?? nil else { return }
            do {
                guard let self = self, self.liste.contains(where: { $0.id == e.id }) else { return }
                e.zielName = (frei as NSString).lastPathComponent; e.zielErsetzen = false
                self.zielEntschieden(e)
            }
        }
    }

    /// nach "Ersetzen"/"Beide behalten": Plan mit dem gewaehlten Ziel; eine fertige Datei wird verschoben, ein angehaltener Film
    /// laeuft weiter, vor dem Start verschwindet nur der Hinweis
    func zielEntschieden(_ e: Eintrag) {
        planen(e)
        if let k = e.kodierer, let pl = e.analyse?.plan { k.optionen.zielErsetzen = e.zielErsetzen; k.optionen.ziel = pl.ziel; k.setzePlan(pl) }
        if let p = e.stand.problem {
            if let l = p.lokal { lokalVerschieben(e, l, p) } else { fortsetzenJetzt(e, p) }
        }
        pruefeZiele(); speichern()
    }

    /// Fortsetzen: fertige Datei ans Ziel verschieben, sonst beim ersten offenen Schritt weitermachen (Zwischenstand), sonst
    /// den Schritt wiederholen (Einlesen)
    public func fortsetzen(_ e: Eintrag) {
        if e.stand.problem?.lokal != nil { fortsetzenGeprueft(e); return }   // nur noch verschieben, braucht keine Zwischendateien
        mitZwischenordner { [weak self] in self?.fortsetzenGeprueft(e) }
    }

    private func fortsetzenGeprueft(_ e: Eintrag) {
        guard let p = e.stand.problem, p.fortsetzbar else { return }
        if let k = p.speicherKennung { gesperrteSpeicher[k] = nil }
        // Laufwerk unter anderem Pfad zurueck (macOS z. B. "T7 1")? Im Hintergrund nachschauen, dann fortsetzen
        let quelle = e.quelle.path, qsp = e.quelleSpeicher, zielOrdnerAlt = zielOrdner?.path, zsp = zielOrdner != nil ? e.zielSpeicher : nil
        Task { @MainActor [weak self] in
            // ohne Zeitgrenze: haengt der Speicher noch, geht es weiter, sobald er antwortet (die Meldung bleibt so lange stehen)
            let (neueQuelle, neuesZiel) = (try? await imEigenenFaden { () -> (String?, String?) in
                var nq: String?, nz: String?
                let nie = Abbruch()
                if Erreichbarkeit.pruefe(quelle, abbruch: nie) != .ja, let sp = qsp, let n = warteAuf(nie, { sp.heutigerPfad(quelle) }) ?? nil, n != quelle { nq = n }
                if let z = zielOrdnerAlt, Erreichbarkeit.pruefe(z, abbruch: nie) != .ja, let sp = zsp, let n = warteAuf(nie, { sp.heutigerPfad(z) }) ?? nil, n != z { nz = n }
                return (nq, nz)
            }) ?? (nil, nil)
            do {
                guard let self = self, self.liste.contains(where: { $0.id == e.id }) else { return }   // inzwischen entfernt
                if let n = neueQuelle, let sp = qsp {
                    // ganzes Laufwerk umlenken: alle Filme dieses Speichers (auch wartende), nicht nur diesen
                    let neueWurzel = String(n.dropLast(quelle.count - sp.wurzel.count))
                    self.speicherUmlenken(sp, neueWurzel)
                }
                if let n = neuesZiel { self.zielOrdner = URL(fileURLWithPath: n, isDirectory: true); e.kodierer?.protokoll.log("Zielordner jetzt unter: " + n) }
                if neuesZiel != nil {
                    for x in self.liste where !x.stand.laeuft { self.planen(x); if let k = x.kodierer, let pl = x.analyse?.plan { k.setzePlan(pl) } }
                }
                self.fortsetzenJetzt(e, p)
            }
        }
    }

    /// Laufwerk ist unter neuem Einhaengepunkt zurueck: Quellen aller Filme dieses Speichers umlenken, Ziele neu planen
    func speicherUmlenken(_ sp: Speicher, _ neueWurzel: String) {
        for x in liste where x.quelleSpeicher?.kennung == sp.kennung && x.quelle.path.hasPrefix(sp.wurzel) {
            let n = neueWurzel + String(x.quelle.path.dropFirst(sp.wurzel.count))
            x.quelleUmlenken(URL(fileURLWithPath: n, isDirectory: false))
            x.analyse?.quelleUmlenken(n); x.kodierer?.quelleUmlenken(n)
            x.quelleSpeicher?.wurzel = neueWurzel
            if !x.stand.laeuft { planen(x); if let k = x.kodierer, let pl = x.analyse?.plan { k.setzePlan(pl) } }
        }
        pruefeZiele()
    }

    func fortsetzenJetzt(_ e: Eintrag, _ p: Problem) {
        guard e.stand.istProblem else { return }
        if let l = p.lokal { lokalVerschieben(e, l, p); return }
        e.abbruch = Abbruch()   // ein frueheres Abbrechen (z. B. Platzwaechter) darf den neuen Versuch nicht beenden
        e.kodierer?.protokoll.log("Fortsetzen (\(p.schritt?.protokollName ?? "-")) ...")
        // aktuelle Einstellungen (bis 1.3.2 lief der Film mit dem alten Zielordner weiter und fragte erneut).
        // Ein behaltener Zwischenstand bleibt gueltig: nur das Ziel folgt (Bild und Ton gehoeren zum Zwischenstand).
        planen(e)
        if let k = e.kodierer, let neu = e.analyse?.plan, let o = e.analyse?.optionen {
            if let w = e.arbeit, !w.aufgeraeumt, w.eingelesen, var alt = k.plan {
                alt.ziel = neu.ziel; k.setzePlan(alt); k.optionen.ziel = neu.ziel; k.optionen.zielErsetzen = e.zielErsetzen
            } else {
                k.optionen = o; k.setzePlan(neu)
            }
        }
        if let w = e.arbeit, !w.aufgeraeumt, e.kodierer != nil {
            if w.kodiert { e.kodatEnde = max(e.kodatEnde, w.kodatBytes); e.stand = .kodiert }
            else if w.eingelesen && w.gesichert { e.videoBytes = w.videoBytes; e.stand = .vorbereitet }
            else { e.stand = .bereit }   // starteEinlesen setzt mit dem behaltenen Zwischenstand fort
        } else if e.analyse?.plan != nil {
            e.arbeit = nil          // Einlesen wiederholen - gleicher Kodierer, gleiches Protokoll (der Fehler bleibt darin sichtbar)
            e.stand = .bereit
        } else {
            e.kodierer = nil; e.arbeit = nil; e.lauf = Laufstatus()
            e.stand = .analyse
        }
        if let z = e.zielDatei { zieleFrischPruefen(z.deletingLastPathComponent().path) } else { pruefeZiele() }
        laufSicherstellen(fuer: [e.id])
        speichern()
        analyseWeiter()
        planeWeiter()
    }

    /// Von vorn beginnen: Zwischenstand weg, der Film wartet wieder (Analyse bleibt). Eine fertige Datei im Ordner
    /// "nicht verschoben" bleibt liegen (nie automatisch loeschen).
    public func vonVorn(_ e: Eintrag) { mitZwischenordner { [weak self] in self?.vonVornGeprueft(e) } }

    private func vonVornGeprueft(_ e: Eintrag) {
        if let k = e.kodierer { if let w = e.arbeit { k.aufraeumen(w) } else { try? FileManager.default.removeItem(atPath: k.tmpPfad) } }
        e.arbeit = nil; e.kodierer = nil; e.lauf = Laufstatus(); e.abbruch = Abbruch()
        e.stand = e.analyse?.plan != nil ? .bereit : .analyse
        planen(e)   // aktuelle Einstellungen, z. B. ein neu gewaehlter Zielordner
        // frische Antwort von macOS zum Zielordner abwarten (bis 1.3.2 verpuffte der erste Klick an einem alten Hinweis)
        if let z = e.zielDatei { zieleFrischPruefen(z.deletingLastPathComponent().path) } else { pruefeZiele() }
        laufSicherstellen(fuer: [e.id])
        speichern()
        analyseWeiter()
        planeWeiter()
    }

    public func erneutAnalysieren(_ e: Eintrag) {
        e.analyse = nil; e.info = nil; e.vorschau = nil
        e.stand = .analyse
        e.analyseText = String(localized: "wartet auf die Analyse")
        speichern()
        analyseWeiter()
    }

    /// fertigen, gepruefter Film aus dem Ordner "nicht verschoben" ans Ziel verschieben (Fortsetzen, auch nach einem Neustart)
    func lokalVerschieben(_ e: Eintrag, _ lokal: String, _ p: Problem) {
        let ziel = zielDatei(e).path
        e.abbruch = Abbruch()
        e.stand = .abschluss
        if e.lauf.schritte.isEmpty { e.lauf.schritte = [(.verschieben, String(localized: "In den Zielordner verschieben"))] }
        e.lauf.schritt = .verschieben; e.lauf.schrittAnteil = 0; e.lauf.schrittStart[.verschieben] = Date()
        e.kodierer?.protokoll.log("Fortsetzen: fertige Datei ans Ziel verschieben ...")
        laufSicherstellen(fuer: [e.id])
        let ab = e.abbruch
        let ordner = (ziel as NSString).deletingLastPathComponent
        let ersetzen = e.zielErsetzen, altePart = e.partDatei
        let partMerken: (String?) -> Void = { [weak self, weak e] pfad in
            DispatchQueue.main.async { MainActor.assumeIsolated { if let e = e { e.partDatei = pfad; self?.speichern() } } }
        }
        Task { @MainActor [weak self] in
            do {
                // dieselbe Funktion wie im normalen Ablauf (bis 1.3.0 eine zweite Kopie mit eigener 60-s-Grenze)
                let bytes = try await imEigenenFaden { () -> Int64 in
                    try ab.fuer {
                        _ = try Kodierer.insZiel(lokal, ziel, ersetzen: ersetzen, altePart: altePart, partMerken: partMerken) { a in
                            Task { @MainActor in e.lauf.schrittAnteil = a }
                        }
                        try? FileManager.default.removeItem(atPath: lokal)
                    }
                    return warteAuf(ab) { Platz.groesse(ziel) } ?? 0
                }
                do {
                    e.kodierer?.protokoll.log("FERTIG: \(ziel) (verschoben aus \(lokal))")
                    e.ergebnisZiel = URL(fileURLWithPath: ziel, isDirectory: false); e.ergebnisBytes = bytes; e.ergebnisSekunden = p.arbeitSekunden ?? 0
                    if let s = e.lauf.schrittStart[.verschieben] { e.lauf.schrittDauer[.verschieben] = Date().timeIntervalSince(s) }
                    e.lauf.fertig = true
                    e.stand = .fertig
                    self?.quelleWegraeumen(e)
                    self?.speichern()
                    if self?.stapelAbbruch == true { self?.pruefeAbbruchFertig(); return }
                    self?.planeWeiter()
                }
            } catch {
                var f = VTFehler.aus(error); f.schritt = .verschieben
                do {
                    guard let self = self else { return }
                    if f.art == .abgebrochen { e.stand = .problem(p); self.pruefeAbbruchFertig(); self.planeWeiter(); return }
                    let speicher = e.zielSpeicher?.name ?? (ordner as NSString).lastPathComponent
                    var neu = Problem.aus(f, erhalten: .fertigeDatei(lokal), speicher: speicher, arbeitSekunden: p.arbeitSekunden, ziel: ziel, zielSeite: true)
                    neu.fortsetzbar = true
                    e.kodierer?.protokoll.log("FEHLER (Verschieben): \(f.text)")
                    e.stand = .problem(neu)
                    self.mitteilung(titel: neu.titel, text: e.name)
                    self.speichern()
                    self.planeWeiter()
                }
            }
        }
    }
}
