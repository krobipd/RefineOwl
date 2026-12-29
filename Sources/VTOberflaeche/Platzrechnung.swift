// Platz auf dem Laufwerk der Zwischendateien: was die Filme der Liste noch brauchen, aus den echten Zahlen des Augenblicks -
// frei minus was die laufenden Filme noch schreiben (aus ihren echten Dateien; das Kodat aus seinem Wachstum hochgerechnet).
import Foundation
import VTCore

@MainActor struct Platzrechnung {
    let liste: [Eintrag]
    /// groesstes Kodat/Video-Verhaeltnis dieses Laufs (nil = noch keins gemessen)
    let kodatVerhaeltnis: Double?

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
            return max(0, Platz.zumEinlesen(e.quellBytes) - belegt)
        case .kodieren:
            guard let w = e.arbeit else { return kodatSchaetzung(e) }
            let jetztKodat = w.kodatBytes, ton = w.tonBytes
            let prognose = e.lauf.kodierAnteilTraegt ? Int64(Double(jetztKodat) / e.lauf.kodierAnteil) : max(jetztKodat, kodatSchaetzung(e))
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

    /// was alle Filme (ausser x) noch brauchen
    func vorbehalt(ohne x: Eintrag? = nil) -> Int64 { liste.filter { $0.id != x?.id }.reduce(0) { $0 + rest($1) } }

    func reichtZumEinlesen(_ e: Eintrag) -> Bool { frei - vorbehalt() - Platz.reserve >= Platz.zumEinlesen(e.quellBytes) }

    /// Platz fuer das Kodat neben den Abschluessen, die noch ausstehen
    func reichtZumUeberlappen(_ e: Eintrag) -> Bool { frei - vorbehalt(ohne: e) - Platz.reserve >= kodatSchaetzung(e) }

    func reichtZumAbschliessen(_ e: Eintrag) -> Bool {
        guard let w = e.arbeit else { return false }
        return frei - vorbehalt(ohne: e) - Platz.boden >= w.kodatBytes + w.tonBytes
    }
}
