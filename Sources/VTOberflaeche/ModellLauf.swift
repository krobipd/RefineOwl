// Lauf der Liste: Starten, Anhalten, Abbrechen, Beenden und der Takt.
import Foundation
import AppKit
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
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in Task { @MainActor in self?.tick() } }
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
        einrichtung.abbrechen()
        Abbruch.shared.abbrechen()
        stoppGeprueft()
    }

    public var laeuftNoch: Bool { liste.contains { $0.stand.laeuft } }

    /// Was beim Beenden verloren ginge - nur dann fragt die App. Fertige Filme sind fertig, wartende bleiben in der Liste, vorab
    /// Eingelesenes ist in Minuten neu eingelesen (bis 1.5.0 fragte sie auch bei angehaltener Liste "Kodieren laeuft").
    public enum Verlust: Equatable, Sendable { case installation, laeuft, kodiert(String) }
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
        zustand = liste.isEmpty ? .bereit : liste.contains { !$0.stand.erledigt } || liste.count == 1 ? .auswahl : .fertig
        if liste.count == 1, let p = liste[0].stand.problem, p.lokal == nil, liste[0].analyse != nil { liste[0].stand = .bereit; zustand = .auswahl }
        pruefeZiele(); speichern()
    }

    /// Zwischendateien eines Films loeschen (ohne Zwischenstand: der Ordner seines Kodierers, falls er schon angelegt war)
    func zwischendateienLoeschen(_ e: Eintrag, _ w: Arbeit? = nil) {
        if let k = e.kodierer { if let w = w ?? e.arbeit { k.aufraeumen(w) } else { try? FileManager.default.removeItem(atPath: k.tmpPfad) } }
        e.arbeit = nil
    }

    /// Zwischenstand eines Eintrags verwerfen, Eintrag wartet wieder (Analyse bleibt)
    func zuruecksetzen(_ e: Eintrag) {
        zwischendateienLoeschen(e)
        e.kodierer = nil; e.verwerfen = false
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
        if AppModell.istApp {
            NSApp?.dockTile.badgeLabel = liste.count < 2 ? nil : "\(liste.filter { $0.stand == .fertig }.count)/\(liste.filter { !$0.stand.istProblem }.count)"
        }
    }
}
