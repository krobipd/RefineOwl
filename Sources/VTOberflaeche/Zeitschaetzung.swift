// Restzeit und Anteile, geschaetzt aus gemessener Erfahrung - Durchsatz in Bildpunkten/s je Klasse und Filter (die Bildgroesse
// nach dem Zuschnitt zaehlt), Einlese-/Verschiebe-Tempo je Speicher, Nacharbeit je GB Ergebnis. Ohne Erfahrung (erster Lauf auf
// einem Mac) feste Werte: 4K ~40 Bilder/s, ohne Filter ~60, 1080p ~130; ~3 s je GB Einlesen; Nacharbeit 16 s je GB (gemessen
// 12-17); Verschieben 500 MB/s. Nur Rechnung, kein eigener Zustand.
import Foundation
import VTCore

@MainActor struct Zeitschaetzung {
    let liste: [Eintrag]
    let jetzt: Date
    /// groesstes Kodat/Video-Verhaeltnis und Tempo je Klasse aus diesem Lauf
    let kodatVerhaeltnis: Double?
    let messFps: [Klasse: Double]
    /// Filme, deren Speicher gerade nicht erreichbar ist (sie warten auf "Fortsetzen" und zaehlen nicht zur Restzeit)
    let gesperrt: Set<UUID>
    let erfahrung = Erfahrungsspeicher.lesen()

    static func schluessel(_ sp: Speicher?) -> String { sp?.kennung ?? "?" }
    /// Bilder/s ohne Erfahrung auf diesem Mac (4K nur kodieren: M4 ~64)
    static func ersatzFps(_ k: Klasse, filter: Bool) -> Double { k == .hd ? 130 : filter ? 40 : 60 }
    /// Dauer der einmaligen Tempo-Messung: 8 Laeufe (1-4 Abschnitte, zwei Durchgaenge) ueber bis 20 s Film + Anlauf je Lauf
    static func messSekunden(_ f: Fakten, _ fps: Double) -> Double { 8 * Tempospeicher.messFenster(f.dauer) * (Bruch.wert(f.fps) ?? 24) / fps + 16 }

    /// erwartetes Tempo eines Films (Bilder/s) aus der Erfahrung dieses Macs
    func erwarteteFps(_ e: Eintrag) -> Double {
        let px = Double(e.zielGroesse.0 * e.zielGroesse.1)
        if px > 0, let mpx = erfahrung.durchsatz[Erfahrung.durchsatzSchluessel(klasse: e.klasse, filter: e.staerke > 0)], mpx > 0 { return mpx * 1e6 / px }
        return messFps[e.klasse] ?? Zeitschaetzung.ersatzFps(e.klasse, filter: e.staerke > 0)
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
        Double(e.quellBytes) / (erfahrung.einlesen[Zeitschaetzung.schluessel(e.quelleSpeicher)] ?? 333e6)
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
        if e.stand == .kodieren, let w = e.arbeit, e.lauf.kodierAnteilTraegt { return Double(w.kodatBytes) / e.lauf.kodierAnteil + ton }
        return Double(e.quellBytes) * (kodatVerhaeltnis ?? 0.5)
    }

    func verschiebenGesamt(_ e: Eintrag) -> Double {
        ergebnisSchaetzung(e) / (erfahrung.schreiben[Zeitschaetzung.schluessel(e.zielSpeicher)] ?? 500e6)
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
    var anteil: Double {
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
    var rest: Double {
        let offen = liste.filter { !$0.stand.erledigt && !($0.stand == .bereit && gesperrt.contains($0.id)) }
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
            r += Zeitschaetzung.messSekunden(f, messFps[f.klasse] ?? Zeitschaetzung.ersatzFps(f.klasse, filter: true))
        }
        return r
    }
}
