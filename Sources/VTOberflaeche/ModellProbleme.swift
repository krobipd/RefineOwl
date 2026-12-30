// Knoepfe einer Problem-Meldung: Fortsetzen, Von vorn, Ziel ersetzen, beide behalten …
import Foundation
import AppKit
import VTCore

/// Knoepfe einer Problem-Meldung
public enum ProblemAktion: Hashable { case fortsetzen, vonVorn, erneutAnalysieren, zielAendern, imFinder, ausListe, ersetzen, beideBehalten, zielAbbrechen }

extension AppModell {

    /// "Aus der Liste nehmen": ist der Film in Arbeit oder hat er einen Zwischenstand, erst fragen (er waere verloren, eventuell
    /// Stunden Arbeit); sonst sofort. Die Frage zeigt die Hauptansicht (entfernenFrage).
    public func entfernenMitFrage(_ e: Eintrag) {
        if e.stand.laeuft || e.arbeit.map({ !$0.aufgeraeumt }) ?? false { entfernenFrageID = e.id; return }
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
            guard let self = self, self.liste.contains(where: { $0.id == e.id }) else { return }
            e.zielName = (frei as NSString).lastPathComponent; e.zielErsetzen = false
            self.zielEntschieden(e)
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
        wiederEinreihen(e)
    }

    /// Ende von Fortsetzen und Von vorn: frische Antwort von macOS zum Zielordner abwarten (bis 1.3.2 verpuffte der erste Klick an
    /// einem alten Hinweis), dann weiter im Durchgang
    private func wiederEinreihen(_ e: Eintrag) {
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
        guard liste.contains(where: { $0.id == e.id }) else { return }   // inzwischen entfernt
        zwischendateienLoeschen(e)
        e.kodierer = nil; e.lauf = Laufstatus(); e.abbruch = Abbruch()
        e.stand = e.analyse?.plan != nil ? .bereit : .analyse
        planen(e)   // aktuelle Einstellungen, z. B. ein neu gewaehlter Zielordner
        wiederEinreihen(e)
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
        let partMerken = partMerker(e)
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
                e.kodierer?.protokoll.log("FERTIG: \(ziel) (verschoben aus \(lokal))")
                if e.wirdEntfernt { self?.teilEntfernt(e); return }
                e.fertigMelden(.init(ziel: ziel, bytes: bytes, sekunden: p.arbeitSekunden ?? 0))
                self?.nachFertig(e)
            } catch {
                var f = VTFehler.aus(error); f.schritt = .verschieben
                guard let self = self else { return }
                if e.wirdEntfernt { self.teilEntfernt(e); return }   // die fertige Datei bleibt im Ordner "nicht verschoben"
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
