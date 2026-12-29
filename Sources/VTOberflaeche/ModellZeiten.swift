// Restzeit und Anteile der Liste fortschreiben, gemessene Zeiten merken.
import Foundation
import VTCore

extension AppModell {

    var zeiten: Zeitschaetzung {
        Zeitschaetzung(liste: liste, jetzt: jetzt, kodatVerhaeltnis: kodatVerhaeltnis, messFps: messFps,
                       gesperrt: gesperrteSpeicher.isEmpty ? [] : Set(liste.filter(gesperrt).map { $0.id }))
    }

    public var listeRest: Double { zeiten.rest }

    /// Zeiten im Takt fortschreiben: Restzeit je Film, Anteile (steigen nur - Schaetzungen werden mit jedem Film genauer,
    /// die Anzeige springt dabei nicht zurueck; 100 % erst, wenn nichts mehr offen ist). Aendert sich, was zur Liste gehoert (Film dazu,
    /// weg, Analyse fertig, Problem), gilt der neue Wert, auch wenn er kleiner ist - sonst bliebe die Anzeige stehen.
    func zeitenAktualisieren() {
        let offen = liste.contains { !$0.stand.erledigt }
        let umfang = liste.filter { !$0.stand.istProblem }.map { "\($0.id)\($0.schaetzBilder > 0)" }
        if umfang != anteilUmfang { anteilUmfang = umfang; listeAnteil = 0 }
        let zeiten = zeiten, a = zeiten.anteil
        listeAnteil = offen ? min(0.999, max(listeAnteil, a)) : (liste.contains { $0.stand == .fertig } ? 1 : listeAnteil)
        for e in liste where e.stand.laeuft || e.stand == .vorbereitet || e.stand == .kodiert {
            let r = zeiten.filmRest(e)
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
        let qk = Zeitschaetzung.schluessel(e.quelleSpeicher), zk = Zeitschaetzung.schluessel(e.zielSpeicher)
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
}
