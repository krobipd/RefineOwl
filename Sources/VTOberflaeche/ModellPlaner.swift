// Stapel: Liste der Reihe nach abarbeiten, Einstellungen einmal fuer alle.
// Zwei Straenge: Hardware-Strang = nur Teil 2 (Kodieren), immer genau ein Film - zwei gleichzeitig bringen nichts, Filter und
// Encoder teilen sich die eine video encode engine (gemessen 08.12.). Neben-Strang = Teil 1 (Einlesen/Sichern) und Teil 3
// (DV erzeugen, Zusammensetzen, Pruefen, Kopieren), immer ein Schritt nach dem anderen. So verschwinden Einlesen und
// Nacharbeit hinter dem Kodieren.
// Platz (reicht er, um neben dem laufenden Film einen zweiten vorzubereiten?): jede
// Entscheidung mit den echten Zahlen des Augenblicks - frei auf der SSD minus was die laufenden Filme noch brauchen
// (aus ihren echten Dateien; das Kodat aus seinem Wachstum hochgerechnet). Vorab-Eingelesenes ist verzichtbar: wird es
// knapp, wird es verworfen und spaeter neu eingelesen. Wegen Platz bricht nie die Liste ab, sie laeuft dann ohne Ueberlappen.
import Foundation
import AppKit
import VTCore

extension AppModell {
    var platz: Platzrechnung { Platzrechnung(liste: liste, kodatVerhaeltnis: kodatVerhaeltnis) }

    /// verzichtbares Vorab-Eingelesenes verwerfen, wenn ein Pflichtschritt Platz braucht (true = etwas frei gemacht)
    /// Vorrang: zuerst vorab Eingelesenes (in Minuten neu eingelesen), dann der behaltene Zwischenstand eines
    /// Films mit Problem (Fortsetzen ist danach nicht mehr moeglich - die Meldung sagt das). Fertige Dateien nie.
    @discardableResult
    func vorabVerwerfen(grund: String) -> Bool {
        if let v = liste.first(where: { $0.stand == .vorbereitet }) {
            v.kodierer?.protokoll.log("Vorab-Einlesen verworfen (\(grund)) - wird später neu eingelesen")
            zuruecksetzen(v)
            return true
        }
        // laufendes Vorab-Einlesen (die Hardware kodiert einen anderen Film): abbrechen, der Film liest spaeter neu ein
        // (bis 1.3.2 nie angeschlossen - der Platzwaechter brach stattdessen das Kodieren ab)
        if liste.contains(where: { $0.stand == .kodieren }), let v = liste.first(where: { $0.stand == .einlesen && !$0.verwerfen }) {
            v.kodierer?.protokoll.log("Vorab-Einlesen abgebrochen (\(grund)) - wird später neu eingelesen")
            v.verwerfen = true
            v.abbruch.abbrechen()
            return true
        }
        if let pe = liste.first(where: { $0.stand.istProblem && $0.arbeit != nil }), var p = pe.stand.problem {
            pe.kodierer?.protokoll.log("Zwischenstand verworfen (\(grund)) - Fortsetzen ist nicht mehr moeglich")
            zwischendateienLoeschen(pe)
            p.fortsetzbar = false
            p.erhalten = String(localized: "Nichts mehr – der Zwischenstand wurde gelöscht, weil ein anderer Film den Platz brauchte.")
            p.tun = String(localized: "Von vorn beginnen.")
            pe.stand = .problem(p)
            speichern()
            return true
        }
        return false
    }

    // --- Planer: was als Naechstes beginnen kann --------------------------------------------------------------

    func planeWeiter() {
        guard zustand == .kodiere, !stapelAbbruch else { return }
        // Ziel-Hinweis aus einer frischen Pruefung seit dem Start (Ziel gibt es schon, Ordner nicht erreichbar): uebersprungen
        for e in liste where e.stand == .bereit && teilnehmend(e) && e.zielHinweis != nil && zielFrisch(e) { ueberspringen(e) }
        platzwaechter()
        if stapel == .laeuft { planeKodieren() }
        planeNebenStrang()
        guard !laeuftNoch else { return }
        if platzmangel() { planeWeiter() } else { planeEnde() }
    }

    private func mitStand(_ s: EintragStand...) -> Eintrag? { liste.first { s.contains($0.stand) } }

    /// naechster Film, der eingelesen werden kann
    private var naechsterFilm: Eintrag? {
        liste.first { $0.stand == .bereit && teilnehmend($0) && zielFrisch($0) && $0.zielHinweis == nil && !gesperrt($0) }
    }

    /// alle 5 s: wird es eng, das verzichtbare Vorab-Eingelesene opfern
    private func platzwaechter() {
        let hw = mitStand(.kodieren)
        if platz.frei < Platz.reserve / 2 && (hw != nil || mitStand(.abschluss) != nil) { vorabVerwerfen(grund: "wenig Platz") }
        // Testschalter VT_TEST_VERWERFEN=1: einmal verwerfen, sobald der laufende Film zur Haelfte kodiert ist
        if Testschalter.wert("VERWERFEN") == "1" && !testVerworfen, let h = hw, h.lauf.kodierAnteil > 0.5, vorabVerwerfen(grund: "Test") { testVerworfen = true }
    }

    /// 1) Hardware-Strang: naechster vorbereiteter Film
    private func planeKodieren() {
        guard mitStand(.kodieren) == nil, let e = mitStand(.vorbereitet), !(messungKommt(e) && analyseLaeuft != nil) else { return }
        // Stehen noch Abschluesse aus, nur ueberlappen, wenn das Kodat (geschaetzt) neben ihnen Platz hat; sonst
        // erst die Abschluesse fertig werden lassen. Steht nichts aus, ist Kodieren Pflicht (Waechter schuetzt).
        guard let a = mitStand(.kodiert, .abschluss), !platz.reichtZumUeberlappen(e) else { starteKodieren(e); return }
        if e.wartegrundProtokolliert { return }
        // bis 1.2.1 stand die Hardware so still, ohne dass es irgendwo stand (gemessen: 10 min)
        e.wartegrundProtokolliert = true
        e.kodierer?.protokoll.log("    wartet mit dem Kodieren auf den Abschluss von \(a.name): \(Platz.gb(platz.frei)) frei, "
                                  + "vorgemerkt \(Platz.gb(platz.vorbehalt(ohne: e))), Reserve \(Platz.gb(Platz.reserve)), Kodat geschaetzt \(Platz.gb(platz.kodatSchaetzung(e)))")
    }

    /// 2) Neben-Strang: Einlesen oder Abschluss, immer eins nach dem anderen
    private func planeNebenStrang() {
        guard mitStand(.einlesen, .abschluss) == nil else { return }
        let hw = mitStand(.kodieren)
        let naechster = stapel == .laeuft && mitStand(.vorbereitet) == nil ? naechsterFilm : nil
        if hw == nil, let e = naechster, platz.reichtZumEinlesen(e) {
            starteEinlesen(e)                                    // Hardware wartet -> zuerst einlesen
        } else if let e = mitStand(.kodiert) {
            if platz.reichtZumAbschliessen(e) || (vorabVerwerfen(grund: "Platz für den Abschluss von \(e.name)") && platz.reichtZumAbschliessen(e)) { starteAbschluss(e) }
        } else if let e = naechster, let h = hw, h.lauf.kodierAnteilTraegt, platz.reichtZumEinlesen(e) {
            starteEinlesen(e)                                    // vorab, waehrend die Hardware kodiert
        }
    }

    /// 3) Nichts laeuft, und ein Schritt passt nicht auf das Laufwerk: Vorab-Eingelesenes opfern, sonst wird der Film ein Problem.
    /// true = die Lage ist eine andere, neu planen
    private func platzmangel() -> Bool {
        if let e = mitStand(.kodiert) {
            if vorabVerwerfen(grund: "Platz für den Abschluss von \(e.name)") { return true }
            let braucht = (e.arbeit?.kodatBytes ?? 0) + (e.arbeit?.tonBytes ?? 0) + Platz.boden
            // Zwischenstand bleibt: nach dem Platzschaffen setzt Fortsetzen beim Zusammenbau fort
            zuWenigPlatz(e, .einsetzen, warum: String(localized: "Zu wenig Platz für den Zusammenbau: \(groesseText(platz.frei)) frei, gebraucht etwa \(groesseText(braucht))"),
                         erhalten: String(localized: "Das kodierte Video ist noch da. Fortsetzen macht beim Schritt „\(schrittName(.einsetzen))“ weiter."))
            return true
        }
        if stapel == .laeuft, mitStand(.vorbereitet) == nil, let e = naechsterFilm {
            if vorabVerwerfen(grund: "Platz für \(e.name)") { return true }
            let braucht = Platz.zumEinlesen(e.quellBytes) + Platz.reserve
            zuWenigPlatz(e, .einlesen, warum: String(localized: "Zu wenig Platz: \(groesseText(platz.frei)) frei, gebraucht etwa \(groesseText(braucht)) (Film + \(groesseText(Platz.reserve)) Reserve)"),
                         erhalten: String(localized: "Noch nichts – Fortsetzen liest den Film neu ein."))
            return true
        }
        return false
    }

    private func zuWenigPlatz(_ e: Eintrag, _ schritt: Schritt, warum: String, erhalten: String) {
        e.stand = .problem(Problem(art: .platzMac, schritt: schritt, titel: PlatzText.titel, warum: warum, erhalten: erhalten,
                                   tun: PlatzText.fortsetzen, fortsetzbar: true))
        mitteilung(titel: PlatzText.titel, text: e.name)
        speichern()
    }

    /// 4) Nichts laeuft und nichts kann beginnen: warten, anhalten oder fertig
    private func planeEnde() {
        let laufend = stapel == .laeuft
        if laufend {
            // Analyse liefert noch Eintraege; Zielordner antwortet noch nicht auf die frische Pruefung (warten, solange macOS wartet);
            // oder nur noch Filme gesperrter Speicher offen (Hinweis + Fortsetzen in der Statusanzeige)
            let wartet = liste.contains { e in
                teilnehmend(e) && (e.stand == .analyse || e.stand == .bereit && (!zielFrisch(e) || e.zielHinweis == nil && gesperrt(e)))
            }
            if wartet { return }
        }
        let offen = liste.contains { ($0.stand == .bereit || $0.stand == .analyse) && teilnehmend($0) || $0.stand == .vorbereitet }
        if !offen { listeFertig() }
        else if stapel == .haeltAn { stapel = .angehalten(String(localized: "nach diesem Film angehalten")); speichern() }
    }

    /// liegt die Quelle dieses Films auf einem gerade nicht erreichbaren Speicher?
    func gesperrt(_ e: Eintrag) -> Bool {
        guard let sp = e.quelleSpeicher else { return false }
        return gesperrteSpeicher[sp.kennung] != nil
    }

    /// Fortsetzen fuer einen ganzen Speicher (Hinweis in der Statusanzeige): Sperre weg, alle Filme mit Problem auf diesem
    /// Speicher fortsetzen; wartende Filme davon werden wieder eingelesen
    public func speicherFortsetzen(_ kennung: String) { mitZwischenordner { [weak self] in self?.speicherFortsetzenGeprueft(kennung) } }

    private func speicherFortsetzenGeprueft(_ kennung: String) {
        gesperrteSpeicher[kennung] = nil
        for e in liste where e.stand.problem?.speicherKennung == kennung && (e.stand.problem?.fortsetzbar ?? false) { fortsetzen(e) }
        laufSicherstellen(fuer: liste.filter { $0.quelleSpeicher?.kennung == kennung }.map { $0.id })
        planeWeiter()
    }

    /// Filme mit Problem bzw. wartende Filme je nicht erreichbarem Speicher (fuer den Hinweis in der Statusanzeige)
    public var wartendeSpeicher: [(kennung: String, name: String, anzahl: Int)] {
        var namen: [String: String] = [:], zahl: [String: Int] = [:]
        for (k, sp) in gesperrteSpeicher { namen[k] = sp.name }
        for e in liste {
            if let p = e.stand.problem, let k = p.speicherKennung, p.fortsetzbar, p.art == .nichtErreichbar || p.art == .haengt {
                namen[k] = namen[k] ?? p.speicher ?? k; zahl[k, default: 0] += 1
            } else if e.stand == .bereit, let sp = e.quelleSpeicher, gesperrteSpeicher[sp.kennung] != nil {
                zahl[sp.kennung, default: 0] += 1
            }
        }
        return namen.keys.sorted().compactMap { k in zahl[k].map { (k, namen[k] ?? k, $0) } }
    }

    func listeFertig() {
        jetzt = Date()
        nurDiese = nil
        defer { stoppGeprueft() }
        if liste.contains(where: { $0.stand == .fertig }) { listeAnteil = 1 }   // die Uhr stoppt vor dem letzten Takt
        stapel = .ruht
        ende()
        speichern()
        let fertig = liste.filter { $0.stand == .fertig }.count, probleme = liste.filter { $0.stand.istProblem }.count
        if liste.count == 1, case .problem(let p) = liste[0].stand {
            fehlerText = p.titel; fehlerProtokoll = liste[0].protokollPfad; zustand = .fehler
            return
        }
        // nur einzelne Filme liefen (Fortsetzen/Von vorn), andere warten noch: zurueck zur Auswahl statt "fertig"
        zustand = liste.contains(where: { $0.stand == .bereit || $0.stand == .analyse }) ? .auswahl : .fertig
        chipFrageStellen()
        if liste.count == 1, let e = liste.first {
            mitteilung(titel: String(localized: "Film fertig"),
                       text: String(localized: "\(e.ergebnisZiel?.lastPathComponent ?? e.name) – \(dauerText(e.ergebnisSekunden)), alle Prüfungen bestanden"))
        } else {
            mitteilung(titel: String(localized: "Liste fertig"),
                       text: probleme > 0 ? String(localized: "\(fertig) fertig") + ", " + String(localized: "\(probleme) Probleme") : String(localized: "\(fertig) fertig"))
        }
        NSApp?.requestUserAttention(.informationalRequest)
    }
}
