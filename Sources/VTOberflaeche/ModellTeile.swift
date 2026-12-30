// Die drei Teile eines Films starten, ihr Ende und ihre Fehler.
import Foundation
import AppKit
import VTCore

extension AppModell {
    // --- Teile starten ---------------------------------------------------------------------------------------

    /// Teil 1 (Neben-Strang): Protokolldatei anlegen, Analyse uebernehmen, einlesen + sichern
    func starteEinlesen(_ e: Eintrag) {
        guard let analyse = e.analyse, let f = analyse.fakten, let p = analyse.plan else { return }
        // Fortsetzen: behaltener Zwischenstand (vollstaendig eingelesen, Sichern abgebrochen) -> gleicher Kodierer, gleiches Protokoll
        let alt = e.arbeit.flatMap { $0.aufgeraeumt ? nil : $0 }
        e.stand = .einlesen
        let neu = e.kodierer == nil   // sonst Fortsetzen: gleicher Kodierer, gleiches Protokoll
        if neu { kodiererAnlegen(e, analyse, f, p) }
        let k = e.kodierer!
        let v = platz.vorbehalt(ohne: e)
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
                if e.wirdEntfernt { self?.teilEntfernt(e); return }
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

    /// Kodierer mit eigenem Protokoll fuer einen Film, der von vorn beginnt
    private func kodiererAnlegen(_ e: Eintrag, _ analyse: Kodierer, _ f: Fakten, _ p: Plan) {
        let logDir = Ablage.protokolle.path
        try? FileManager.default.createDirectory(atPath: logDir, withIntermediateDirectories: true)
        var stamp = AppModell.stempel()
        let name = Platz.passenderName(String(e.quelle.deletingPathExtension().lastPathComponent.prefix(60)), "", bytes: 200)
        var n = 2   // gleiche Sekunde, gleicher Film (Von vorn): nie ein vorhandenes Protokoll ueberschreiben
        while FileManager.default.fileExists(atPath: "\(logDir)/\(stamp)-\(name).log") { stamp = AppModell.stempel() + "-\(n)"; n += 1 }
        let pfad = "\(logDir)/\(stamp)-\(name).log"
        e.protokollPfad = pfad
        let prot = Protokoll(pfad: pfad, aufEreignis: { [weak self, weak e] ev in Task { @MainActor in if let e = e { self?.ereignis(e, ev) } } })   // weak aussen, siehe analyseWeiter
        e.kodierer = Kodierer(quelle: analyse.quelle, optionen: analyse.optionen, protokoll: prot, vtenc: vtenc, version: AppModell.fassung, stamp: stamp)
        e.lauf = neuerLauf(e, f, p)
        zeitenAktualisieren()   // Restzeit gleich aus der Erfahrung, nicht erst im naechsten Takt
    }

    /// Kodierer fuer die Teile 2 und 3: Platznot beim Kodieren opfert zuerst Vorab-Eingelesenes (aus dem Faden des
    /// Platzwaechters, Antwort aus dem Hauptfaden); die .part-Datei beim Verschieben wird im Listenstand gemerkt
    func kodiererAnbinden(_ e: Eintrag, _ k: Kodierer) {
        k.platzKnapp = { [weak self] in
            DispatchQueue.main.sync { MainActor.assumeIsolated { self?.vorabVerwerfen(grund: "unter \(Platz.gb(Platz.boden)) frei beim Kodieren") ?? false } }
        }
        k.altePart = e.partDatei
        k.partMerken = partMerker(e)
    }
    /// merkt den Namen der .part-Datei im Listenstand (aus dem Faden des Kopierens gerufen)
    func partMerker(_ e: Eintrag) -> @Sendable (String?) -> Void {
        { [weak self, weak e] pfad in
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
                if e.wirdEntfernt { self.teilEntfernt(e); return }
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
        let v = platz.vorbehalt(ohne: e)
        k.platzVorbehalt = { v }
        kodiererAnbinden(e, k)
        let ab = e.abbruch
        Task { @MainActor [weak self] in
            do {
                let erg = try await imEigenenFaden { let r = try ab.fuer { try k.abschliessen(w) }; k.aufraeumen(w); return r }
                e.arbeit = nil
                if e.wirdEntfernt { self?.teilEntfernt(e); return }
                e.fertigMelden(erg)
                self?.erfahrungMerken(e, teil: 3)
                self?.nachFertig(e)
            } catch {
                self?.teilFehler(e, error, teil: 3)
            }
        }
    }

    /// Film liegt am Ziel: Quelle wegraeumen (falls gewuenscht), Liste sichern, weiter im Durchgang
    func nachFertig(_ e: Eintrag) {
        quelleWegraeumen(e)
        speichern()
        if stapelAbbruch { pruefeAbbruchFertig() } else { planeWeiter() }
    }

    /// Fehler eines Teils: trifft nur diesen Eintrag. Abbrechen/Verwerfen -> wartet wieder. Sonst Problem mit Meldung und
    /// Knoepfen; ein vollstaendig eingelesener/kodierter Zwischenstand bleibt fuer "Fortsetzen" (Platz-Vorrang siehe
    /// vorabVerwerfen). Ob es ein Speicherfehler ist, steht schon im Fehler (Fehlermeldung von macOS, Tabelle Speicherfehler) -
    /// bis 1.3.0 fragte hier eine eigene Nachschau mit 5-s-Grenze nach.
    func teilFehler(_ e: Eintrag, _ error: Error, teil: Int) {
        let f = VTFehler.aus(error)
        let w = e.arbeit ?? e.kodierer?.letzteArbeit
        if e.wirdEntfernt { teilEntfernt(e, w); return }   // eine fertige Datei im Ordner "nicht verschoben" bleibt liegen
        // abgebrochen/verworfen -> wartet wieder; liegt der fertige Film schon in "nicht verschoben" (Abbrechen beim Verschieben),
        // bleibt er als Problem mit Fortsetzen stehen
        if (stapelAbbruch || e.verwerfen || f.art == .abgebrochen) && w?.lokal == nil {
            zuruecksetzen(e)
            pruefeAbbruchFertig()
            planeWeiter()
            return
        }
        if teil == 1 && f.art == .platzMac && !(w?.eingelesen ?? false) && platzKommtNoch(e) { spaeterEinlesen(e); return }

        let p = problem(e, f, w, erhalten: zwischenstandNachFehler(e, w, f, teil: teil))
        if let s = e.lauf.schritt, e.lauf.schrittDauer[s] == nil { e.lauf.schrittStoppen() }
        e.lauf.pauseSeit = Date(); e.lauf.wartetAufTeil = false
        e.stand = .problem(p)
        // ohne das Laufwerk scheitern auch alle weiteren Filme: anhalten statt einen nach dem anderen zum Problem machen
        if f.art == .zwischenWeg && !stapelAbbruch { stapel = .angehalten(p.titel) }
        if !stapelAbbruch { mitteilung(titel: p.titel, text: e.name) }
        speichern()
        if stapelAbbruch { pruefeAbbruchFertig() }
        planeWeiter()
    }

    /// ein anderer Film gibt noch Platz frei
    private func platzKommtNoch(_ e: Eintrag) -> Bool { liste.contains { $0.id != e.id && [.kodieren, .kodiert, .abschluss].contains($0.stand) } }

    /// Platz fuer ein Vorab-Einlesen reichte beim Start doch nicht (der Platz aenderte sich zwischen Planen und Start): kein
    /// Problem - der Film wartet, bis ein laufender Film Platz freigibt (bis 1.3.2 ein Problem). Laeuft sonst nichts mehr,
    /// meldet planeWeiter den Platzmangel wie bisher.
    private func spaeterEinlesen(_ e: Eintrag) {
        e.kodierer?.protokoll.log("    wartet mit dem Einlesen auf Platz - ein anderer Film gibt ihn frei")
        if let p = e.protokollPfad { try? FileManager.default.removeItem(atPath: p) }   // dieser Versuch hat nichts getan
        e.protokollPfad = nil
        zuruecksetzen(e)
        planeWeiter()
    }

    /// Was nach dem Fehler bleibt: die fertige Datei, der Zwischenstand fuer "Fortsetzen" oder nichts (Zwischendateien weg)
    private func zwischenstandNachFehler(_ e: Eintrag, _ w: Arbeit?, _ f: VTFehler, teil: Int) -> Erhalten {
        let wiederholbar = [.nichtErreichbar, .haengt, .platzMac, .programm, .intern, .zielVoll, .zielUngeeignet].contains(f.art)
        if let l = w?.lokal {   // fertige, gepruefte Datei liegt im Ordner "nicht verschoben"
            zwischendateienLoeschen(e, w)
            return .fertigeDatei(l)
        }
        if let w = w, !w.aufgeraeumt, w.eingelesen, wiederholbar {
            e.arbeit = w
            return w.kodiert ? .kodiert : .eingelesen
        }
        zwischendateienLoeschen(e, w)
        return teil == 1 && wiederholbar ? .einlesenWiederholbar : .nichts
    }

    private func problem(_ e: Eintrag, _ f: VTFehler, _ w: Arbeit?, erhalten: Erhalten) -> Problem {
        let quelleSeite = f.schritt == .einlesen || f.schritt == .analyse
        let sp = quelleSeite ? e.quelleSpeicher : e.zielSpeicher
        let name = sp?.name ?? (quelleSeite ? e.quelle : zielDatei(e)).deletingLastPathComponent().lastPathComponent
        var p = Problem.aus(f, erhalten: erhalten, speicher: name, arbeitSekunden: w.map { Date().timeIntervalSince($0.start) - $0.wartezeit },
                            ziel: zielDatei(e).path, zielSeite: !quelleSeite)
        if f.art == .nichtErreichbar || f.art == .haengt {
            p.speicherKennung = sp?.kennung ?? name
            // Quelle weg: andere Filme dieses Speichers nicht mehr einlesen, bis man fortsetzt (die uebrigen laufen weiter)
            if quelleSeite, let sp = sp { gesperrteSpeicher[sp.kennung] = sp }
        }
        return p
    }

    /// Ende eines Teils (vorbereitet, kodiert): laufenden Schritt abschliessen (seine Dauer stoppt hier, nicht erst beim
    /// naechsten Schritt - bis 1.2.1 zaehlte so die ganze Wartezeit mit, z. B. "sichern" 1:11 h statt 71 s) und die Wartezeit
    /// bis zum naechsten Teil beginnen
    func teilEnde(_ e: Eintrag) {
        e.lauf.schrittStoppen()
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
        let gemerkt = Tempospeicher.geltend(), messen = gemerkt == nil && p.staerke > 0
        l.schritte = schrittListe(f, p, speicher: e.quelleSpeicher, tempoMessen: messen)
        l.tempoSekunden = messen ? Zeitschaetzung.messSekunden(f, messFps[f.klasse] ?? Zeitschaetzung.ersatzFps(f.klasse, filter: true)) : 0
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
            if let alt = e.lauf.schritt, alt != n, e.lauf.schrittDauer[alt] == nil { e.lauf.schrittStoppen() }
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
}
