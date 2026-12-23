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
import UserNotifications
import VTCore

extension AppModell {

    // --- Starten / Anhalten / Abbrechen -----------------------------------------------------------------------

    /// "Alle starten" (bzw. "Kodieren" bei einem Film)
    public func alleStarten() {
        guard zustand == .auswahl, !startbar.isEmpty else { return }
        mitZwischenordner { [weak self] in
            guard let self = self, self.zustand == .auswahl, !self.startbar.isEmpty else { return }
            self.planeAlle()
            self.nurDiese = nil
            self.laufBeginnen()
            self.speichern()
            self.planeWeiter()
        }
    }

    /// `dann` nur, wenn der gewaehlte Ordner fuer Zwischendateien da und beschreibbar ist, sonst eine Meldung. Nie still auf den Mac
    /// ausweichen: wer ein Laufwerk waehlt, hat auf dem Mac meist zu wenig Platz.
    func mitZwischenordner(_ dann: @escaping () -> Void) {
        guard let o = werte.zwischenordner else { dann(); return }
        Task { @MainActor [weak self] in
            let da = (try? await imEigenenFaden { try ZielProblem.pruefe(ordner: o, bytes: nil, abbruch: Abbruch()) == nil }) ?? false
            if da { dann(); return }
            self?.meldung = String(localized: "Der Ordner für Zwischendateien ist nicht erreichbar oder schreibgeschützt: \(o)\nDas Laufwerk anschließen oder in den Einstellungen unter „Speicher“ einen anderen Ordner wählen.")
        }
    }

    /// Film mit Ziel-Hinweis (aus einer frischen Pruefung seit dem Start) ueberspringen -> Problem mit Knoepfen. Ziel gibt es
    /// schon: die Frage Ersetzen / Beide behalten / Abbrechen.
    func ueberspringen(_ e: Eintrag) {
        let titel = String(localized: "übersprungen: \(e.zielHinweis!)")
        if e.zielHinweisArt == .zielVorhanden {
            e.stand = .problem(.einfach(.zielVorhanden, titel: titel, warum: zielFrage(zielDatei(e).lastPathComponent)))
            return
        }
        // Zielordner nicht erreichbar: warten, bis er wieder da ist (bis 1.3.2 riet die Meldung zu einem anderen Ordner);
        // schreibgeschuetzt: anderen Zielordner waehlen
        if e.zielHinweisArt == .nichtErreichbar {
            let z = zielDatei(e).deletingLastPathComponent()
            let name = e.zielSpeicher?.name ?? z.lastPathComponent
            e.stand = .problem(.einfach(.zielUngeeignet, titel: titel, tun: String(localized: "Sobald „\(name)“ wieder erreichbar ist: Von vorn beginnen.")))
            return
        }
        e.stand = .problem(.einfach(e.zielHinweisArt, titel: titel, tun: String(localized: "Einen anderen Zielordner wählen, dann von vorn beginnen.")))
    }

    /// Lauf beginnt (Uhr, Ruhezustand verhindern, Mitteilungen). Die Zielordner werden frisch geprueft: uebersprungen wird nur
    /// nach einer Antwort von macOS seit diesem Start (bis 1.3.2 galt ein alter Hinweis "nicht erreichbar" weiter).
    func laufBeginnen() {
        stapelAbbruch = false
        stapel = .laeuft
        stapelStart = Date(); jetzt = Date()
        pausenzeit = 0; pauseSeit = nil
        listeAnteil = 0
        zustand = .kodiere
        wachPruefen()
        // Takt auch, solange ein Menue oder ein Oeffnen-Fenster offen ist (Standard-Modus aller Fenster, bis 1.3.2 nur default)
        let t = Timer(timeInterval: 1, repeats: true) { _ in Task { @MainActor [weak self] in self?.tick() } }
        RunLoop.main.add(t, forMode: .common)
        uhr = t
        if AppModell.istApp { Mitteilungen.anmelden() }
        zieleFrischPruefen()
        // Testschalter HAENGEN_ABFRAGEN=n: n Dateiabfragen haengen bis Programmende (mehr als Kerne) - die Liste muss weiterlaufen
        if let t = Testschalter.wert("HAENGEN_ABFRAGEN"), let n = Int(t), Testschalter.einmal("HAENGEN_ABFRAGEN") {
            for _ in 0..<n { Task { _ = try? await imEigenenFaden { warteAuf(Abbruch()) { () -> Bool in while true { sleep(3600) } } } } }
        }
    }

    /// Liste angehalten und kein Teil laeuft mehr: es passiert nichts, bis man fortsetzt
    public var ruhtAngehalten: Bool { if case .angehalten = stapel { return !laeuftNoch }; return false }

    /// Der Mac bleibt wach, solange die Liste arbeitet - nicht, waehrend sie angehalten ist (bis 1.5.0 auch dann). Im Takt geprueft.
    func wachPruefen() {
        if zustand == .kodiere && !ruhtAngehalten {
            if aktivitaet == nil {
                aktivitaet = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled, .userInitiated], reason: "RefineOwl kodiert")
            }
        } else { schlafErlauben() }
    }
    func schlafErlauben() {
        guard let a = aktivitaet else { return }
        ProcessInfo.processInfo.endActivity(a); aktivitaet = nil
        updates.nachholen?()   // waehrend des Kodierens sucht die App nicht nach Updates
    }

    /// Zielordner neu fragen; bis die Antwort da ist, beginnt kein Film dieses Ordners
    func zieleFrischPruefen(_ ordner: String? = nil) {
        if let o = ordner { frischGeprueft.remove(o); zielOrdnerProblem[o] = nil } else { frischGeprueft = []; zielOrdnerProblem = [:] }
        pruefeZiele()
    }

    /// Ziel dieses Films seit dem Start frisch geprueft?
    func zielFrisch(_ e: Eintrag) -> Bool {
        guard let z = e.zielDatei else { return false }
        return frischGeprueft.contains(z.deletingLastPathComponent().path)
    }

    /// Nimmt dieser Film am laufenden Durchgang teil? (Fortsetzen/Von vorn bei einem Film ausserhalb eines Durchgangs startet nur
    /// diesen; bis 1.3.2 startete die ganze Liste)
    func teilnehmend(_ e: Eintrag) -> Bool { nurDiese?.contains(e.id) ?? true }

    /// Fortsetzen/Von vorn aus der Auswahl, der Fertig- oder Fehleransicht: laeuft die Liste, reiht sich der Film ein (und sie
    /// laeuft weiter, falls angehalten); sonst beginnt ein Durchgang nur mit diesem Film (diesen Filmen)
    func laufSicherstellen(fuer ids: [UUID]) {
        if zustand == .kodiere {
            if nurDiese != nil { nurDiese?.formUnion(ids) }
            if case .angehalten = stapel { stapel = .laeuft } else if stapel == .ruht { stapel = .laeuft }
            for id in ids { if let e = liste.first(where: { $0.id == id }), let z = e.zielDatei { zieleFrischPruefen(z.deletingLastPathComponent().path) } }
            return
        }
        nurDiese = Set(ids)
        laufBeginnen()
    }

    /// Einzelfilm-Name aus 1.0 (Knopf "Kodieren")
    public func kodieren() { alleStarten() }

    /// "Nach diesem Film anhalten": laufendes Kodieren und Abschluesse werden fertig, nichts Neues beginnt
    public func anhalten() { if stapel == .laeuft { stapel = .haeltAn; planeWeiter() } }

    public func weiter() {
        if case .angehalten = stapel {
            mitZwischenordner { [weak self] in self?.stapel = .laeuft; self?.planeWeiter() }
        } else if stapel == .haeltAn { stapel = .laeuft; planeWeiter() }
    }

    /// Abbrechen: alle laufenden Teile beenden, Zwischendateien weg; Fertiges bleibt fertig, der Rest wartet wieder
    public func abbrechen() {
        guard zustand == .kodiere else { return }
        stapelAbbruch = true
        for e in liste where e.stand.laeuft { e.abbruch.abbrechen() }
        for e in liste where e.stand == .vorbereitet || e.stand == .kodiert { zuruecksetzen(e) }
        pruefeAbbruchFertig()
    }

    /// App beenden (AppDelegate): alles abbrechen, auch die Analyse und eine laufende Homebrew-Installation. `danach` laeuft,
    /// sobald nichts mehr laeuft - ohne Uhr und ohne Zeitgrenze (bis 1.3.2 wartete eine Uhr, die laut Apple in diesem Zustand
    /// nicht laeuft, dazu eine eigene 60-s-Grenze)
    public func beenden(danach: (() -> Void)? = nil) {
        if let d = danach { nachStopp.append(d) }
        stapelAbbruch = true
        for e in liste where e.stand.laeuft { e.abbruch.abbrechen() }
        analyseAbbruch?.abbrechen()
        installAbbrechen()
        Abbruch.shared.abbrechen()
        stoppGeprueft()
    }

    public var laeuftNoch: Bool { liste.contains { $0.stand.laeuft } }

    /// Was beim Beenden verloren ginge - nur dann fragt die App. Fertige Filme sind fertig, wartende bleiben in der Liste, vorab
    /// Eingelesenes ist in Minuten neu eingelesen (bis 1.5.0 fragte sie auch bei angehaltener Liste "Kodieren laeuft").
    public enum Verlust: Equatable { case installation, laeuft, kodiert(String) }
    public var verlustBeimBeenden: Verlust? {
        if zustand == .installiere { return .installation }
        if laeuftNoch { return .laeuft }
        // kodiert, aber noch nicht zusammengesetzt (wartet oder haengt an einem Problem): das Kodieren waere umsonst gewesen
        return liste.first { $0.stand == .kodiert || ($0.stand.istProblem && $0.arbeit?.kodiert == true) }.map { .kodiert($0.name) }
    }
    /// Beenden muss noch warten: ein Teil laeuft oder die Homebrew-Installation
    public var stopptNoch: Bool { laeuftNoch || zustand == .installiere }

    /// Beenden wartet: laeuft nichts mehr (keine Teile, keine Installation), die App darf zugehen
    func stoppGeprueft() {
        guard !nachStopp.isEmpty, !laeuftNoch, zustand != .installiere else { return }
        let f = nachStopp; nachStopp = []
        for x in f { x() }
    }

    func pruefeAbbruchFertig() {
        defer { stoppGeprueft() }
        guard stapelAbbruch, !laeuftNoch else { return }
        stapelAbbruch = false
        stapel = .ruht
        nurDiese = nil
        ende()
        zustand = liste.contains { !$0.stand.erledigt } || liste.count == 1 ? .auswahl : .fertig
        if liste.count == 1, let p = liste[0].stand.problem, p.lokal == nil, liste[0].analyse != nil { liste[0].stand = .bereit; zustand = .auswahl }
        pruefeZiele(); speichern()
    }

    /// Zwischenstand eines Eintrags verwerfen, Eintrag wartet wieder (Analyse bleibt)
    func zuruecksetzen(_ e: Eintrag) {
        if let k = e.kodierer, let w = e.arbeit { k.aufraeumen(w) }
        else if let k = e.kodierer { try? FileManager.default.removeItem(atPath: k.tmpPfad) }
        e.arbeit = nil; e.kodierer = nil; e.verwerfen = false
        e.lauf = Laufstatus()
        e.stand = e.analyse?.plan != nil ? .bereit : .analyse
    }

    // --- Takt: Uhr, Platzwaechter, Dock --------------------------------------------------------------------------

    func tick() {
        jetzt = Date()
        for e in liste where e.stand.laeuft || e.stand == .vorbereitet || e.stand == .kodiert || e.stand.istProblem { e.lauf.jetzt = jetzt }
        zeitenAktualisieren()
        wachPruefen()
        takt += 1
        if takt % 5 == 0 { planeWeiter() }
        if AppModell.istApp && liste.count > 1 {
            NSApp?.dockTile.badgeLabel = "\(liste.filter { $0.stand == .fertig }.count)/\(liste.filter { !$0.stand.istProblem }.count)"
        }
    }

    // --- Platz -----------------------------------------------------------------------------------------------

    var frei: Int64 { Platz.frei(AppModell.tempBasis) }

    /// Kodat-Schaetzung fuer einen Film, der noch nicht kodiert: groesstes Kodat/Video-Verhaeltnis dieses Laufs, ohne
    /// Erfahrung das Video selbst (vorsichtig). Nur fuer verzichtbare Ueberlappung - Pflichtschritte laufen auch ohne.
    func kodatSchaetzung(_ e: Eintrag) -> Int64 {
        let v = e.arbeit?.videoBytes ?? e.quellBytes
        return Int64(Double(v) * (kodatVerhaeltnis ?? 1.0))
    }

    /// Was ein laufender/wartender Eintrag ab jetzt noch zusaetzlich auf der SSD braucht (Bytes, echte Dateien)
    func rest(_ e: Eintrag) -> Int64 {
        switch e.stand {
        case .einlesen:
            let belegt = e.kodierer.map { Platz.belegt($0.tmpPfad) } ?? 0
            return max(0, Int64(Double(e.quellBytes) * 1.02) - belegt)
        case .kodieren:
            guard let w = e.arbeit else { return kodatSchaetzung(e) }
            let jetztKodat = w.kodatBytes, ton = w.tonBytes
            let anteil = e.lauf.gesamt > 0 ? Double(e.lauf.bilder) / Double(e.lauf.gesamt) : 0
            let prognose = anteil >= 0.03 ? Int64(Double(jetztKodat) / anteil) : max(jetztKodat, kodatSchaetzung(e))
            // bis Ende Teil 2: Kodat waechst; Teil 3 braucht danach Kodat + Ton zusaetzlich, video.mov ist dann weg
            return max(0, prognose - jetztKodat) + max(0, prognose + ton - e.videoBytes)
        case .kodiert:
            guard let w = e.arbeit else { return 0 }
            return e.kodatEnde + w.tonBytes
        case .abschluss:
            guard let w = e.arbeit else { return 0 }
            return max(0, 2 * (e.kodatEnde + w.tonBytes) - w.belegt)
        default:
            return 0
        }
    }

    func vorbehalt(ohne x: Eintrag? = nil) -> Int64 { liste.filter { $0.id != x?.id }.reduce(0) { $0 + rest($1) } }

    func platzFuerEinlesen(_ e: Eintrag) -> Bool { frei - vorbehalt() - Platz.reserve >= Int64(Double(e.quellBytes) * 1.02) }

    func platzFuerAbschluss(_ e: Eintrag) -> Bool {
        guard let w = e.arbeit else { return false }
        return frei - vorbehalt(ohne: e) - Platz.boden >= w.kodatBytes + w.tonBytes
    }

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
        // laufendes Vorab-Einlesen (die Hardware kodiert einen anderen Film): abbrechen, der Film liest spaeter neu ein (
        // bis 1.3.2 nie angeschlossen - der Platzwaechter brach stattdessen das Kodieren ab)
        if liste.contains(where: { $0.stand == .kodieren }), let v = liste.first(where: { $0.stand == .einlesen && !$0.verwerfen }) {
            v.kodierer?.protokoll.log("Vorab-Einlesen abgebrochen (\(grund)) - wird später neu eingelesen")
            v.verwerfen = true
            v.abbruch.abbrechen()
            return true
        }
        if let pe = liste.first(where: { $0.stand.istProblem && $0.arbeit != nil }), var p = pe.stand.problem {
            pe.kodierer?.protokoll.log("Zwischenstand verworfen (\(grund)) - Fortsetzen ist nicht mehr moeglich")
            if let k = pe.kodierer, let w = pe.arbeit { k.aufraeumen(w) }
            pe.arbeit = nil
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
        let laufend = stapel == .laeuft
        // Ziel-Hinweis aus einer frischen Pruefung seit dem Start (Ziel gibt es schon, Ordner nicht erreichbar): uebersprungen
        for e in liste where e.stand == .bereit && teilnehmend(e) && e.zielHinweis != nil && zielFrisch(e) { ueberspringen(e) }
        let hw = liste.first { $0.stand == .kodieren }
        // Platzwaechter (alle 5 s): wird es eng, das verzichtbare Vorab-Eingelesene opfern
        if frei < Platz.reserve / 2 && (hw != nil || liste.contains { $0.stand == .abschluss }) { vorabVerwerfen(grund: "wenig Platz") }
        // Testschalter VT_TEST_VERWERFEN=1: einmal verwerfen, sobald der laufende Film zur Haelfte kodiert ist
        if Testschalter.wert("VERWERFEN") == "1" && !testVerworfen, let h = hw, h.lauf.gesamt > 0,
           Double(h.lauf.bilder) / Double(h.lauf.gesamt) > 0.5, vorabVerwerfen(grund: "Test") { testVerworfen = true }

        // 1) Hardware-Strang: naechster vorbereiteter Film
        if hw == nil && laufend, let e = liste.first(where: { $0.stand == .vorbereitet }), !(messungKommt(e) && analyseLaeuft != nil) {
            // Stehen noch Abschluesse aus, nur ueberlappen, wenn das Kodat (geschaetzt) neben ihnen Platz hat; sonst
            // erst die Abschluesse fertig werden lassen. Steht nichts aus, ist Kodieren Pflicht (Waechter schuetzt).
            let ausstehend = liste.contains { $0.stand == .kodiert || $0.stand == .abschluss }
            if !ausstehend || frei - vorbehalt(ohne: e) - Platz.reserve >= kodatSchaetzung(e) { starteKodieren(e) }
            else if !e.wartegrundProtokolliert, let a = liste.first(where: { $0.stand == .kodiert || $0.stand == .abschluss }) {
                // bis 1.2.1 stand die Hardware so still, ohne dass es irgendwo stand (gemessen: 10 min)
                e.wartegrundProtokolliert = true
                e.kodierer?.protokoll.log("    wartet mit dem Kodieren auf den Abschluss von \(a.name): \(Platz.gb(frei)) frei, "
                                          + "vorgemerkt \(Platz.gb(vorbehalt(ohne: e))), Reserve \(Platz.gb(Platz.reserve)), Kodat geschaetzt \(Platz.gb(kodatSchaetzung(e)))")
            }
        }
        // 2) Neben-Strang
        if !liste.contains(where: { $0.stand == .einlesen || $0.stand == .abschluss }) {
            let hwJetzt = liste.first { $0.stand == .kodieren }
            let naechster = liste.first { $0.stand == .bereit && teilnehmend($0) && zielFrisch($0) && $0.zielHinweis == nil && !gesperrt($0) }
            let vorbereitetDa = liste.contains { $0.stand == .vorbereitet }
            if laufend, hwJetzt == nil, !vorbereitetDa, let e = naechster, platzFuerEinlesen(e) {
                starteEinlesen(e)                                    // Hardware wartet -> zuerst einlesen
            } else if let e = liste.first(where: { $0.stand == .kodiert }) {
                if platzFuerAbschluss(e) { starteAbschluss(e) }
                else if vorabVerwerfen(grund: "Platz für den Abschluss von \(e.name)"), platzFuerAbschluss(e) { starteAbschluss(e) }
            } else if laufend, !vorbereitetDa, let e = naechster, let h = hwJetzt,
                      h.lauf.gesamt > 0, Double(h.lauf.bilder) / Double(h.lauf.gesamt) >= 0.03, platzFuerEinlesen(e) {
                starteEinlesen(e)                                    // vorab, waehrend die Hardware kodiert
            }
        }
        // 3) Nichts laeuft mehr: fertig, angehalten oder ein Schritt passt nie
        guard !laeuftNoch else { return }
        if let e = liste.first(where: { $0.stand == .kodiert }) {
            if vorabVerwerfen(grund: "Platz für den Abschluss von \(e.name)") { planeWeiter(); return }
            let braucht = (e.arbeit?.kodatBytes ?? 0) + (e.arbeit?.tonBytes ?? 0) + Platz.boden
            // Zwischenstand bleibt: nach dem Platzschaffen setzt Fortsetzen beim Zusammenbau fort
            e.stand = .problem(Problem(art: .platzMac, schritt: .einsetzen, titel: PlatzText.titel,
                                       warum: String(localized: "Zu wenig Platz für den Zusammenbau: \(groesseText(frei)) frei, gebraucht etwa \(groesseText(braucht))"),
                                       erhalten: String(localized: "Das kodierte Video ist noch da. Fortsetzen macht beim Schritt „\(schrittName(.einsetzen))“ weiter."),
                                       tun: PlatzText.fortsetzen, fortsetzbar: true))
            mitteilung(titel: PlatzText.titel, text: e.name)
            speichern(); planeWeiter(); return
        }
        if laufend, !liste.contains(where: { $0.stand == .vorbereitet }),
           let e = liste.first(where: { $0.stand == .bereit && teilnehmend($0) && zielFrisch($0) && $0.zielHinweis == nil && !gesperrt($0) }) {
            if vorabVerwerfen(grund: "Platz für \(e.name)") { planeWeiter(); return }
            let braucht = Int64(Double(e.quellBytes) * 1.02) + Platz.reserve
            e.stand = .problem(Problem(art: .platzMac, schritt: .einlesen, titel: PlatzText.titel,
                                       warum: String(localized: "Zu wenig Platz: \(groesseText(frei)) frei, gebraucht etwa \(groesseText(braucht)) (Film + \(groesseText(Platz.reserve)) Reserve)"),
                                       erhalten: String(localized: "Noch nichts – Fortsetzen liest den Film neu ein."),
                                       tun: PlatzText.fortsetzen, fortsetzbar: true))
            mitteilung(titel: PlatzText.titel, text: e.name)
            speichern(); planeWeiter(); return
        }
        if liste.contains(where: { $0.stand == .analyse && teilnehmend($0) }) && laufend { return }   // Analyse liefert noch Eintraege
        // nur noch Filme gesperrter Speicher offen: die Liste wartet (Hinweis + Fortsetzen in der Statusanzeige)
        if laufend && liste.contains(where: { $0.stand == .bereit && teilnehmend($0) && $0.zielHinweis == nil && gesperrt($0) }) { return }
        // Zielordner antwortet noch nicht auf die frische Pruefung: warten, solange macOS wartet
        if laufend && liste.contains(where: { $0.stand == .bereit && teilnehmend($0) && !zielFrisch($0) }) { return }
        let offen = liste.contains { ($0.stand == .bereit || $0.stand == .analyse) && teilnehmend($0) || $0.stand == .vorbereitet }
        if offen && stapel == .haeltAn { stapel = .angehalten(String(localized: "nach diesem Film angehalten")); speichern(); return }
        if offen && !laufend { return }
        if !offen { listeFertig() }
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

    // --- Teile starten ---------------------------------------------------------------------------------------

    /// Teil 1 (Neben-Strang): Protokolldatei anlegen, Analyse uebernehmen, einlesen + sichern
    func starteEinlesen(_ e: Eintrag) {
        guard let analyse = e.analyse, let f = analyse.fakten, let p = analyse.plan else { return }
        // Fortsetzen: behaltener Zwischenstand (vollstaendig eingelesen, Sichern abgebrochen) -> gleicher Kodierer, gleiches Protokoll
        let alt = e.arbeit.flatMap { $0.aufgeraeumt ? nil : $0 }
        e.stand = .einlesen
        let neu = e.kodierer == nil   // sonst Fortsetzen: gleicher Kodierer, gleiches Protokoll
        if neu {
            let logDir = Ablage.protokolle.path
            try? FileManager.default.createDirectory(atPath: logDir, withIntermediateDirectories: true)
            var stamp = AppModell.stempel()
            let name = Platz.passenderName(String(e.quelle.deletingPathExtension().lastPathComponent.prefix(60)), "", bytes: 200)
            var n = 2   // gleiche Sekunde, gleicher Film (Von vorn): nie ein vorhandenes Protokoll ueberschreiben
            while FileManager.default.fileExists(atPath: "\(logDir)/\(stamp)-\(name).log") { stamp = AppModell.stempel() + "-\(n)"; n += 1 }
            let pfad = "\(logDir)/\(stamp)-\(name).log"
            e.protokollPfad = pfad
            let prot = Protokoll(pfad: pfad)
            prot.aufEreignis = { ev in Task { @MainActor [weak self, weak e] in if let e = e { self?.ereignis(e, ev) } } }
            e.kodierer = Kodierer(quelle: analyse.quelle, optionen: analyse.optionen, protokoll: prot, vtenc: vtenc, version: AppModell.fassung, stamp: stamp)
            e.lauf = neuerLauf(e, f, p)
            zeitenAktualisieren()   // Restzeit gleich aus der Erfahrung, nicht erst im naechsten Takt
        }
        let k = e.kodierer!
        let v = vorbehalt(ohne: e)
        k.platzVorbehalt = { v }
        kodiererAnbinden(e, k)
        e.abbruch = Abbruch()
        laufWeiter(e)
        let ab = e.abbruch
        let start = e.lauf.start, wartezeit = e.lauf.wartezeit
        Task { @MainActor [weak self] in
            do {
                let w = try await imEigenenFaden {
                    if neu { try k.uebernimm(von: analyse) }
                    return try ab.fuer { try k.vorbereiten(start: start, wartezeitBisher: wartezeit, fortsetzen: alt) }
                }
                e.arbeit = w; e.videoBytes = w.videoBytes
                if e.verwerfen || self?.stapelAbbruch == true { self?.zuruecksetzen(e); self?.pruefeAbbruchFertig(); self?.planeWeiter(); return }
                self?.teilEnde(e)
                self?.erfahrungMerken(e, teil: 1)
                e.stand = .vorbereitet
                self?.planeWeiter()
            } catch {
                self?.teilFehler(e, error, teil: 1)
            }
        }
    }

    /// Kodierer fuer die Teile 2 und 3: Platznot beim Kodieren opfert zuerst Vorab-Eingelesenes (aus dem Faden des
    /// Platzwaechters, Antwort aus dem Hauptfaden); die .part-Datei beim Verschieben wird im Listenstand gemerkt
    func kodiererAnbinden(_ e: Eintrag, _ k: Kodierer) {
        k.platzKnapp = { [weak self] in
            DispatchQueue.main.sync { MainActor.assumeIsolated { self?.vorabVerwerfen(grund: "unter \(Platz.gb(Platz.boden)) frei beim Kodieren") ?? false } }
        }
        k.altePart = e.partDatei
        k.partMerken = { [weak self, weak e] pfad in
            DispatchQueue.main.async { MainActor.assumeIsolated { if let e = e, pfad != nil || e.partDatei != nil { e.partDatei = pfad; self?.speichern() } } }
        }
    }

    /// Teil 2 (Hardware-Strang): Abschnittszahl/Tempo-Messung + Kodieren
    /// misst dieser Film beim Kodieren das Tempo (noch nichts gemerkt, mit Entrauschen)?
    func messungKommt(_ e: Eintrag) -> Bool { e.staerke > 0 && Tempospeicher.geltend() == nil }

    /// Tempo-Messung steht an oder laeuft: dann keine neue Analyse (sie wuerde den Messwert verfaelschen - er wird gemerkt)
    var messungBlockiert: Bool {
        guard stapel == .laeuft || stapel == .haeltAn, Tempospeicher.geltend() == nil else { return false }
        return liste.contains { ($0.stand == .vorbereitet && $0.staerke > 0) || ($0.stand == .kodieren && $0.lauf.tempoSekunden > 0 && $0.lauf.schritt != .kodieren) }
    }

    func starteKodieren(_ e: Eintrag) {
        guard let k = e.kodierer, let w = e.arbeit else { return }
        // lag vorab eingelesen lange herum (Liste angehalten): macOS raeumt den Temp-Ordner nach 3 Tagen -> neu einlesen
        if !FileManager.default.fileExists(atPath: w.tmp + "/video.mov") || !FileManager.default.fileExists(atPath: w.tmp + "/aux.mka") {
            k.protokoll.log("Vorab Eingelesenes fehlt (macOS-Temp-Ordner aufgeraeumt?) - wird neu eingelesen")
            zuruecksetzen(e); planeWeiter(); return
        }
        e.stand = .kodieren
        e.videoBytes = w.videoBytes
        laufWeiter(e)
        let ab = e.abbruch
        Task { @MainActor [weak self] in
            do {
                let kodat = try await imEigenenFaden { try ab.fuer { try k.kodierePhase(w) }; return w.kodatBytes }
                guard let self = self else { return }
                if e.videoBytes > 0 { self.kodatVerhaeltnis = max(self.kodatVerhaeltnis ?? 0, Double(kodat) / Double(e.videoBytes)) }
                if e.lauf.fps > 1 { self.messFps[e.klasse] = e.lauf.fps }
                e.kodatEnde = kodat
                self.teilEnde(e)
                self.erfahrungMerken(e, teil: 2)
                e.stand = .kodiert
                if self.stapelAbbruch { self.zuruecksetzen(e); self.pruefeAbbruchFertig(); return }
                self.planeWeiter()
            } catch {
                self?.teilFehler(e, error, teil: 2)
            }
        }
    }

    /// Teil 3 (Neben-Strang): DV erzeugen, einsetzen, zusammensetzen, pruefen, kopieren
    func starteAbschluss(_ e: Eintrag) {
        guard let k = e.kodierer, let w = e.arbeit else { return }
        e.stand = .abschluss
        laufWeiter(e)
        e.lauf.abschlussStart = Date()
        let v = vorbehalt(ohne: e)
        k.platzVorbehalt = { v }
        kodiererAnbinden(e, k)
        let ab = e.abbruch
        Task { @MainActor [weak self] in
            do {
                let erg = try await imEigenenFaden { let r = try ab.fuer { try k.abschliessen(w) }; k.aufraeumen(w); return r }
                e.ergebnisZiel = URL(fileURLWithPath: erg.ziel, isDirectory: false); e.ergebnisBytes = erg.bytes; e.ergebnisSekunden = erg.sekunden
                e.arbeit = nil
                if let s = e.lauf.schritt, let t = e.lauf.schrittStart[s] { e.lauf.schrittDauer[s] = Date().timeIntervalSince(t) }
                e.lauf.fertig = true
                e.stand = .fertig
                self?.erfahrungMerken(e, teil: 3)
                self?.quelleWegraeumen(e)
                self?.speichern()
                if self?.stapelAbbruch == true { self?.pruefeAbbruchFertig(); return }
                self?.planeWeiter()
            } catch {
                self?.teilFehler(e, error, teil: 3)
            }
        }
    }

    /// Fehler eines Teils: trifft nur diesen Eintrag. Abbrechen/Verwerfen -> wartet wieder. Sonst Problem mit Meldung und
    /// Knoepfen; ein vollstaendig eingelesener/kodierter Zwischenstand bleibt fuer "Fortsetzen" (Platz-Vorrang siehe
    /// vorabVerwerfen). Ob es ein Speicherfehler ist, steht schon im Fehler (Fehlermeldung von macOS, Tabelle Speicherfehler) -
    /// bis 1.3.0 fragte hier eine eigene Nachschau mit 5-s-Grenze nach.
    func teilFehler(_ e: Eintrag, _ error: Error, teil: Int) {
        let f = VTFehler.aus(error)
        let w = e.arbeit ?? e.kodierer?.letzteArbeit
        // abgebrochen/verworfen -> wartet wieder; liegt der fertige Film schon in "nicht verschoben" (Abbrechen beim Verschieben),
        // bleibt er als Problem mit Fortsetzen stehen
        if (stapelAbbruch || e.verwerfen || f.art == .abgebrochen) && w?.lokal == nil {
            zuruecksetzen(e)
            pruefeAbbruchFertig()
            planeWeiter()
            return
        }
        // Platz fuer ein Vorab-Einlesen reichte beim Start doch nicht (der Platz aenderte sich zwischen Planen und Start): kein
        // Problem - der Film wartet, bis ein laufender Film Platz freigibt (bis 1.3.2 ein Problem). Laeuft sonst nichts mehr,
        // meldet planeWeiter den Platzmangel wie bisher.
        if teil == 1 && f.art == .platzMac && !(w?.eingelesen ?? false)
            && liste.contains(where: { $0.id != e.id && [.kodieren, .kodiert, .abschluss].contains($0.stand) }) {
            e.kodierer?.protokoll.log("    wartet mit dem Einlesen auf Platz - ein anderer Film gibt ihn frei")
            if let p = e.protokollPfad { try? FileManager.default.removeItem(atPath: p) }   // dieser Versuch hat nichts getan
            e.protokollPfad = nil
            zuruecksetzen(e)
            planeWeiter()
            return
        }
        let wiederholbar: Set<FehlerArt> = [.nichtErreichbar, .haengt, .platzMac, .programm, .intern, .zielVoll, .zielUngeeignet]
        var erhalten = Erhalten.nichts
        var sekunden: Double? = nil
        if let w = w { sekunden = Date().timeIntervalSince(w.start) - w.wartezeit }
        if let l = w?.lokal {
            erhalten = .fertigeDatei(l)                       // fertige, gepruefte Datei liegt im Ordner "nicht verschoben"
            if let k = e.kodierer, let w = w { k.aufraeumen(w) }
            e.arbeit = nil
        } else if let w = w, !w.aufgeraeumt, w.eingelesen, wiederholbar.contains(f.art) {
            e.arbeit = w
            erhalten = w.kodiert ? .kodiert : .eingelesen
        } else {
            if let k = e.kodierer { if let w = w { k.aufraeumen(w) } else { try? FileManager.default.removeItem(atPath: k.tmpPfad) } }
            e.arbeit = nil
            if teil == 1 && wiederholbar.contains(f.art) { erhalten = .einlesenWiederholbar }
        }
        let quelleSeite = f.schritt == .einlesen || f.schritt == .analyse
        let ordner = zielDatei(e).deletingLastPathComponent()
        let speicher = quelleSeite ? (e.quelleSpeicher?.name ?? e.quelle.deletingLastPathComponent().lastPathComponent)
            : (e.zielSpeicher?.name ?? ordner.lastPathComponent)
        var p = Problem.aus(f, erhalten: erhalten, speicher: speicher, arbeitSekunden: sekunden, ziel: zielDatei(e).path, zielSeite: !quelleSeite)
        if f.art == .nichtErreichbar || f.art == .haengt {
            let sp = quelleSeite ? e.quelleSpeicher : e.zielSpeicher
            p.speicherKennung = sp?.kennung ?? speicher
            // Quelle weg: andere Filme dieses Speichers nicht mehr einlesen, bis man fortsetzt (die uebrigen laufen weiter)
            if quelleSeite, let sp = sp { gesperrteSpeicher[sp.kennung] = sp }
        }
        if let s = e.lauf.schritt, let t = e.lauf.schrittStart[s], e.lauf.schrittDauer[s] == nil { e.lauf.schrittDauer[s] = Date().timeIntervalSince(t) }
        e.lauf.pauseSeit = Date(); e.lauf.wartetAufTeil = false
        e.stand = .problem(p)
        // ohne das Laufwerk scheitern auch alle weiteren Filme: anhalten statt einen nach dem anderen zum Problem machen
        if f.art == .zwischenWeg && !stapelAbbruch { stapel = .angehalten(p.titel) }
        if !stapelAbbruch { mitteilung(titel: p.titel, text: e.name) }
        speichern()
        if stapelAbbruch { pruefeAbbruchFertig() }
        planeWeiter()
    }

    /// Ende eines Teils (vorbereitet, kodiert): laufenden Schritt abschliessen (seine Dauer stoppt hier, nicht erst beim
    /// naechsten Schritt - bis 1.2.1 zaehlte so die ganze Wartezeit mit, z. B. "sichern" 1:11 h statt 71 s) und die Wartezeit
    /// bis zum naechsten Teil beginnen
    func teilEnde(_ e: Eintrag) {
        if let s = e.lauf.schritt, let t = e.lauf.schrittStart[s] { e.lauf.schrittDauer[s] = Date().timeIntervalSince(t) }
        e.lauf.pauseSeit = Date(); e.lauf.wartetAufTeil = true
    }

    /// naechster Teil beginnt: Wartezeit abschliessen
    func laufWeiter(_ e: Eintrag) {
        if let p = e.lauf.pauseSeit { e.lauf.wartezeit += Date().timeIntervalSince(p); e.lauf.pauseSeit = nil }
        e.lauf.wartetAufTeil = false
    }

    // --- Statusdaten je Eintrag --------------------------------------------------------------------------------

    func neuerLauf(_ e: Eintrag, _ f: Fakten, _ p: Plan) -> Laufstatus {
        var l = Laufstatus()
        l.schaetzFps = messFps[f.klasse] ?? (f.klasse == .hd ? 130 : p.staerke == 0 ? 60 : 40)   // 4K nur kodieren: M4 ~64
        let gemerkt = Tempospeicher.geltend()
        l.schritte = schrittListe(f, p, speicher: e.quelleSpeicher, tempoMessen: gemerkt == nil && p.staerke > 0)
        // Messung: 8 Laeufe (1-4 Abschnitte, zwei Durchgaenge) ueber bis 20 s Film + Anlauf je Lauf
        l.tempoSekunden = gemerkt == nil && p.staerke > 0 ? 8 * min(20, f.dauer * 0.6) * (Bruch.wert(f.fps) ?? 24) / l.schaetzFps + 16 : 0
        l.abschnitte = gemerkt?.abschnitte ?? 0
        l.staerkeText = p.staerke == 0 ? String(localized: "aus") : punktZeile([stufeName(e.stufe), komma(p.staerke)])
        l.bildText = bildmass(p.zielW, p.zielH)
        l.dvText = f.dvProfil != 0 ? String(localized: "übernommen") : p.dvErzeugen == .hdr10plus ? String(localized: "aus HDR10+ erzeugt")
            : p.dvErzeugen == .messung ? String(localized: "aus Messung erzeugt") : String(localized: "keins")
        l.zielText = (zielOrdner ?? e.quelle.deletingLastPathComponent()).lastPathComponent
        return l
    }

    func ereignis(_ e: Eintrag, _ ev: Ereignis) {
        switch ev {
        case .schritt(let n):
            // Dauer des vorigen Schritts nur setzen, wenn sie nicht schon am Teilende gestoppt wurde (Wartezeit zaehlt nicht)
            if let alt = e.lauf.schritt, alt != n, let s = e.lauf.schrittStart[alt], e.lauf.schrittDauer[alt] == nil {
                e.lauf.schrittDauer[alt] = Date().timeIntervalSince(s)
            }
            e.lauf.schritt = n; e.lauf.schrittAnteil = 0; e.lauf.schrittStart[n] = Date(); e.lauf.schrittDauer[n] = nil
        case .fortschritt(let n, let a): if n == e.lauf.schritt { e.lauf.schrittAnteil = a }
        case .kodieren(let b, let g, let fps): e.lauf.bilder = b; e.lauf.gesamt = g; e.lauf.fps = fps
        case .abschnitte(let n, let herkunft):
            e.lauf.abschnitte = n
            // gemerkter Wert (z. B. vom Film davor gemessen): der Messschritt entfaellt
            if case .ebenGemessen = herkunft {} else { e.lauf.schritte.removeAll { $0.0 == .tempo } }
            e.lauf.tempoSekunden = 0
            analyseWeiter()   // war waehrend der Messung angehalten
        case .analyse: break  // nur waehrend der Analyse (eigener Meldeweg in analyseWeiter)
        }
    }

    // --- Zeiten: Schaetzungen aus gemessener Erfahrung - Durchsatz in Bildpunkten/s je Klasse und Filter (die
    // Bildgroesse nach dem Zuschnitt zaehlt), Einlese-/Verschiebe-Tempo je Speicher, Nacharbeit je GB Ergebnis. Ohne Erfahrung
    // (erster Lauf auf einem Mac) die bisherigen Werte: 4K ~40 Bilder/s, ohne Filter ~60, 1080p ~130; ~3 s je GB Einlesen;
    // Nacharbeit 16 s je GB (gemessen 12-17); Verschieben 500 MB/s.

    var erfahrung: Erfahrung { Erfahrungsspeicher.lesen() }
    func speicherSchluessel(_ sp: Speicher?) -> String { sp?.kennung ?? "?" }
    func ersatzFps(_ e: Eintrag) -> Double { e.klasse == .hd ? 130 : e.staerke == 0 ? 60 : 40 }

    /// erwartetes Tempo eines Films (Bilder/s) aus der Erfahrung dieses Macs
    func erwarteteFps(_ e: Eintrag) -> Double {
        let px = Double(e.zielGroesse.0 * e.zielGroesse.1)
        if px > 0, let mpx = erfahrung.durchsatz[Erfahrung.durchsatzSchluessel(klasse: e.klasse, filter: e.staerke > 0)], mpx > 0 { return mpx * 1e6 / px }
        return messFps[e.klasse] ?? ersatzFps(e)
    }

    /// Tempo fuer die Restzeit: der gemessene Schnitt, am Anfang mit der Erwartung gemischt (sie zaehlt wie eine Minute Kodieren).
    /// Der Schnitt enthaelt den Anlauf - bis 1.4.4 sprang die Restzeit deshalb am Anfang jedes Films kurz um Stunden.
    func kodierFps(_ e: Eintrag) -> Double {
        let erwartet = erwarteteFps(e), b = Double(e.lauf.bilder), fps = e.lauf.fps
        guard b > 0, fps > 0 else { return erwartet }
        return (b + 60 * erwartet) / (b / fps + 60)
    }

    /// Kodierzeit eines Films insgesamt (s)
    func kodierGesamt(_ e: Eintrag) -> Double { Double(e.bilder) / kodierFps(e) }

    /// Geschaetzte Arbeit eines Films (s). Noch nicht analysierte Filme zaehlen wie der Durchschnitt der bekannten, fertige aus einem
    /// frueheren Lauf mit ihrer gemerkten Dauer (bis 1.4.4 zaehlten beide fast nichts: nach einem Neustart zeigte eine halb fertige
    /// Liste 2 %, und nach dem Hinzufuegen von Filmen blieb die Anzeige stehen).
    func arbeit(_ e: Eintrag) -> (ein: Double, kod: Double, ab: Double) {
        if e.schaetzBilder > 0 { return (einlesenGesamt(e), kodierGesamt(e), abschlussGesamt(e)) }
        if e.stand == .fertig && e.ergebnisSekunden > 0 { return (0, e.ergebnisSekunden, 0) }
        let bekannt = liste.filter { $0.schaetzBilder > 0 }, n = Double(bekannt.count)
        if n == 0 { return (0, 0, 0) }
        return (bekannt.reduce(0) { $0 + einlesenGesamt($1) } / n, bekannt.reduce(0) { $0 + kodierGesamt($1) } / n,
                bekannt.reduce(0) { $0 + abschlussGesamt($1) } / n)
    }

    /// noch offene Kodierzeit (s), mit einmaliger Tempo-Messung
    func kodierRest(_ e: Eintrag) -> Double {
        var r: Double
        switch e.stand {
        case .kodieren:
            r = Double(max(0, e.bilder - e.lauf.bilder)) / kodierFps(e)
        case .kodiert, .abschluss, .fertig, .problem: return 0
        default: r = arbeit(e).kod
        }
        if e.lauf.tempoSekunden > 0 {
            if e.lauf.schritt == .tempo { r += e.lauf.tempoSekunden * (1 - e.lauf.schrittAnteil) }
            else if e.lauf.schritt == nil || e.lauf.schritt! < .tempo { r += e.lauf.tempoSekunden }
        }
        return r
    }

    func einlesenGesamt(_ e: Eintrag) -> Double {
        Double(e.quellBytes) / (erfahrung.einlesen[speicherSchluessel(e.quelleSpeicher)] ?? 333e6)
    }

    func einlesenRest(_ e: Eintrag) -> Double {
        switch e.stand {
        case .einlesen: return e.lauf.schritt == .einlesen ? einlesenGesamt(e) * (1 - e.lauf.schrittAnteil) : 5
        case .analyse, .bereit: return arbeit(e).ein
        default: return 0
        }
    }

    /// Groesse des Ergebnisses (Bytes): echt, sonst aus dem Kodat bzw. seinem Wachstum, sonst aus Quelle x Kodat-Verhaeltnis
    func ergebnisSchaetzung(_ e: Eintrag) -> Double {
        if e.ergebnisBytes > 0 { return Double(e.ergebnisBytes) }
        let ton = Double(e.arbeit?.tonBytes ?? 0)
        if e.kodatEnde > 0 { return Double(e.kodatEnde) + ton }
        if e.stand == .kodieren, let w = e.arbeit, e.lauf.gesamt > 0, e.lauf.bilder > 0 {
            let anteil = Double(e.lauf.bilder) / Double(e.lauf.gesamt)
            if anteil >= 0.03 { return Double(w.kodatBytes) / anteil + ton }
        }
        return Double(e.quellBytes) * (kodatVerhaeltnis ?? 0.5)
    }

    func verschiebenGesamt(_ e: Eintrag) -> Double {
        ergebnisSchaetzung(e) / (erfahrung.schreiben[speicherSchluessel(e.zielSpeicher)] ?? 500e6)
    }
    func nacharbeitGesamt(_ e: Eintrag) -> Double { ergebnisSchaetzung(e) / 1e9 * (erfahrung.nacharbeit ?? 16) }
    func abschlussGesamt(_ e: Eintrag) -> Double { nacharbeitGesamt(e) + verschiebenGesamt(e) }

    /// noch offene Nacharbeit + Verschieben (s) - zaehlt im Abschluss herunter (bis 1.2.1 stand sie still)
    func abschlussRest(_ e: Eintrag) -> Double {
        switch e.stand {
        case .abschluss:
            if e.lauf.schritt == .verschieben { return verschiebenGesamt(e) * (1 - e.lauf.schrittAnteil) }
            let seit = e.lauf.abschlussStart.map { jetzt.timeIntervalSince($0) } ?? 0
            return max(nacharbeitGesamt(e) * 0.05, nacharbeitGesamt(e) - seit) + verschiebenGesamt(e)
        case .fertig, .problem: return 0
        default: return arbeit(e).ab
        }
    }

    /// Restzeit eines Films (Einzelansicht, Kacheln)
    func filmRest(_ e: Eintrag) -> Double { einlesenRest(e) + kodierRest(e) + abschlussRest(e) }

    /// Anteil der Liste nach geschaetzter Arbeit (Einlesen + Kodieren + Abschluss je Film), ohne Filme mit Problem
    func listeAnteilBerechnet() -> Double {
        var g = 0.0, d = 0.0
        for e in liste where !e.stand.istProblem {
            let (ein, kod, ab) = arbeit(e)
            let total = ein + kod + ab
            var done = 0.0
            switch e.stand {
            case .fertig: done = total
            case .abschluss: done = ein + kod + max(0, ab - abschlussRest(e))
            case .kodiert: done = ein + kod
            case .kodieren: done = ein + max(0, kod - kodierRest(e))
            case .vorbereitet: done = ein
            case .einlesen: done = max(0, ein - einlesenRest(e))
            default: done = 0
            }
            g += total; d += min(done, total)
        }
        return g > 0 ? min(1, d / g) : 0
    }

    /// Restzeit der Liste entlang des kritischen Pfads: noch zu kodieren (alle offenen Filme) + Einlesen, wenn die Hardware
    /// darauf wartet + Abschluss des letzten Films + Abschluss, auf den die Hardware gerade wartet (Platz). Filme gesperrter
    /// Speicher zaehlen nicht (sie warten auf dein Fortsetzen).
    public var listeRest: Double {
        let offen = liste.filter { !$0.stand.erledigt && !($0.stand == .bereit && gesperrt($0)) }
        guard !offen.isEmpty else { return 0 }
        let hw = offen.first { $0.stand == .kodieren }
        let vorbereitet = offen.contains { $0.stand == .vorbereitet }
        var r = offen.reduce(0.0) { $0 + kodierRest($1) }
        if hw == nil && !vorbereitet, let n = offen.first(where: { [.bereit, .einlesen, .analyse].contains($0.stand) }) {
            r += einlesenRest(n)
        } else if let h = hw, let n = offen.first(where: { $0.stand == .einlesen }) {
            r += max(0, einlesenRest(n) - kodierRest(h))
        }
        let zuKodieren = offen.contains { [.analyse, .bereit, .einlesen, .vorbereitet, .kodieren].contains($0.stand) }
        if zuKodieren {
            if let letzter = offen.last { r += abschlussRest(letzter) }
            if hw == nil && vorbereitet, let a = offen.first(where: { $0.stand == .abschluss || $0.stand == .kodiert }) { r += abschlussRest(a) }
        } else {
            r += offen.filter { $0.stand == .kodiert || $0.stand == .abschluss }.reduce(0.0) { $0 + abschlussRest($1) }
        }
        if Tempospeicher.geltend() == nil, !offen.contains(where: { $0.lauf.tempoSekunden > 0 }),
           let e = offen.first(where: { $0.stand == .bereit && $0.staerke > 0 }), let f = e.analyse?.fakten {
            r += 8 * min(20, f.dauer * 0.6) * (Bruch.wert(f.fps) ?? 24) / (f.klasse == .hd ? 130 : 40) + 16
        }
        return r
    }

    /// Zeiten im Takt fortschreiben: Restzeit je Film, Anteile (steigen nur - Schaetzungen werden mit jedem Film genauer,
    /// die Anzeige springt dabei nicht zurueck; 100 % erst, wenn nichts mehr offen ist). Aendert sich, was zur Liste gehoert (Film dazu,
    /// weg, Analyse fertig, Problem), gilt der neue Wert, auch wenn er kleiner ist - sonst bliebe die Anzeige stehen.
    func zeitenAktualisieren() {
        let offen = liste.contains { !$0.stand.erledigt }
        let umfang = liste.filter { !$0.stand.istProblem }.map { "\($0.id)\($0.schaetzBilder > 0)" }
        if umfang != anteilUmfang { anteilUmfang = umfang; listeAnteil = 0 }
        let a = listeAnteilBerechnet()
        listeAnteil = offen ? min(0.999, max(listeAnteil, a)) : (liste.contains { $0.stand == .fertig } ? 1 : listeAnteil)
        for e in liste where e.stand.laeuft || e.stand == .vorbereitet || e.stand == .kodiert {
            let r = filmRest(e)
            e.lauf.restSekunden = r
            let v = e.lauf.vergangen
            e.lauf.anteil = min(0.999, max(e.lauf.anteil, v + r > 0 ? v / (v + r) : 0))
        }
    }

    /// Messwerte eines Films in die Erfahrung dieses Macs uebernehmen (zu kurze Stuecke zaehlen nicht)
    func erfahrungMerken(_ e: Eintrag, teil: Int) {
        let ein = e.lauf.schrittDauer[.einlesen] ?? 0, quellBytes = e.quellBytes
        let px = Double(e.zielGroesse.0 * e.zielGroesse.1), fps = e.lauf.fps, gesamt = e.lauf.gesamt
        let klasse = e.klasse, filter = e.staerke > 0
        let qk = speicherSchluessel(e.quelleSpeicher), zk = speicherSchluessel(e.zielSpeicher)
        let verschieben = e.lauf.schrittDauer[.verschieben] ?? 0, bytes = Double(e.ergebnisBytes)
        let nach = e.lauf.abschlussStart.flatMap { s in e.lauf.schrittStart[.verschieben].map { $0.timeIntervalSince(s) } } ?? 0
        Erfahrungsspeicher.merken { x in
            switch teil {
            case 1:
                if ein > 5 && quellBytes > 0 { x.einlesen[qk] = Erfahrungsspeicher.glaetten(x.einlesen[qk], Double(quellBytes) / ein) }
            case 2:
                // zu kurze Stuecke verfaelschen den Durchsatz (Anlauf); mit VT_TEST_DATEN (Testablage) zaehlen auch Samples
                let mindest = Testschalter.wert("DATEN") != nil ? 500 : 2000
                if fps > 1 && px > 0 && gesamt >= mindest {
                    let k = Erfahrung.durchsatzSchluessel(klasse: klasse, filter: filter)
                    x.durchsatz[k] = Erfahrungsspeicher.glaetten(x.durchsatz[k], fps * px / 1e6)
                }
            default:
                if verschieben > 3 && bytes > 0 { x.schreiben[zk] = Erfahrungsspeicher.glaetten(x.schreiben[zk], bytes / verschieben) }
                if nach > 10 && bytes > 1e9 { x.nacharbeit = Erfahrungsspeicher.glaetten(x.nacharbeit, nach / (bytes / 1e9)) }
            }
        }
    }

    public var listeFertigUm: Date { jetzt.addingTimeInterval(listeRest) }

    public func anzahl(_ f: ListenFilter) -> Int { liste.filter { passt($0, f) }.count }

    public func passt(_ e: Eintrag, _ f: ListenFilter?) -> Bool {
        guard let f = f else { return true }
        switch f {
        case .fertig: return e.stand == .fertig
        case .laeuft: return e.stand.laeuft || e.stand == .kodiert
        case .vorbereitet: return e.stand == .vorbereitet
        case .wartet: return e.stand == .analyse || e.stand == .bereit
        case .probleme: return e.stand.istProblem
        }
    }

    // --- Liste speichern / laden (uebersteht Neustart; Unterbrochenes beginnt von vorn) -------------------------

    static var listenDatei: URL {
        Ablage.daten.appendingPathComponent("liste-\(ProcessInfo.processInfo.processName).json", isDirectory: false)
    }

    struct Gespeichert: Codable {
        struct E: Codable { var quelle: String; var stand: String; var grund: String?; var ziel: String?; var bytes: Int64?; var sekunden: Double?; var protokoll: String?
                            var problem: Problem?; var part: String? }
        var zielOrdner: String?
        var eintraege: [E]
    }

    func speichern() {
        let d = Gespeichert(zielOrdner: zielOrdner?.path,
                            eintraege: liste.map { e in
                                let pr = e.stand.problem
                                return .init(quelle: e.quelle.path, stand: e.stand == .fertig ? "fertig" : pr != nil ? "problem" : "wartet",
                                             grund: pr?.titel, ziel: e.ergebnisZiel?.path, bytes: e.ergebnisBytes, sekunden: e.ergebnisSekunden,
                                             protokoll: e.protokollPfad, problem: pr, part: e.partDatei)
                            })
        let f = AppModell.listenDatei
        if !liste.contains(where: { !$0.stand.erledigt || $0.stand.istProblem }) {
            try? FileManager.default.removeItem(at: f); return   // nichts offen, keine Probleme: beim naechsten Start leer beginnen
        }
        try? FileManager.default.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(d) { try? data.write(to: f, options: .atomic) }
    }

    func ladeListe() {
        guard liste.isEmpty, let data = try? Data(contentsOf: AppModell.listenDatei),
              let d = try? JSONDecoder().decode(Gespeichert.self, from: data),
              d.eintraege.contains(where: { $0.stand == "wartet" || $0.stand == "problem" }) else { return }
        if let z = d.zielOrdner { zielOrdner = URL(fileURLWithPath: z, isDirectory: true) }
        for g in d.eintraege {
            let e = Eintrag(quelle: URL(fileURLWithPath: g.quelle, isDirectory: false))
            e.partDatei = g.part   // .part eines abgebrochenen Verschiebens: der naechste Versuch dieses Films loescht genau sie
            switch g.stand {
            case "fertig":
                e.stand = .fertig; e.ergebnisZiel = g.ziel.map { URL(fileURLWithPath: $0, isDirectory: false) }
                e.ergebnisBytes = g.bytes ?? 0; e.ergebnisSekunden = g.sekunden ?? 0; e.protokollPfad = g.protokoll
            case "problem":
                // Meldungen bleiben nach einem Neustart; Zwischenstaende nicht (Temp-Ordner wird beim Start geleert) -
                // Fortsetzen geht dann nur, wenn die fertige Datei im Ordner "nicht verschoben" liegt
                var p = g.problem ?? .einfach(.intern, titel: g.grund ?? "?")
                if let l = p.lokal, FileManager.default.fileExists(atPath: l) { p.fortsetzbar = true }
                else {
                    if p.fortsetzbar && p.lokal == nil {
                        p.erhalten = String(localized: "Nichts mehr – nach dem Neustart der App sind die Zwischendateien weg.")
                        p.tun = String(localized: "Von vorn beginnen.")
                    }
                    p.lokal = nil; p.fortsetzbar = false
                }
                e.stand = .problem(p); e.protokollPfad = g.protokoll
            default: break
            }
            liste.append(e)
        }
        auswahlID = liste.first { !$0.stand.erledigt }?.id
        zustand = .auswahl
        analyseWeiter()
    }
}
