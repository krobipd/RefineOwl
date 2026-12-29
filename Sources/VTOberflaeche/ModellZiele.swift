// Einstellungen fuer die ganze Liste -> Plan je Film; Zielordner und Zieldatei.
import Foundation
import AppKit
import VTCore

extension AppModell {

    public func planeAlle() {
        for e in liste where e.stand == .bereit { planen(e) }
        pruefeZiele()
    }

    /// Optionen -> Plan (ohne neue Messung); aktualisiert Anzeige
    func planen(_ e: Eintrag) {
        guard let k = e.analyse, let f = k.fakten else { return }
        var o = k.optionen
        let p = einstellung(Aufloesung(f.w, f.h))
        o.stufe = p.stufe; o.eigeneStaerke = p.eigeneStaerke; o.qualitaet = Double(p.qualitaet) / 100
        o.zuschnitt = p.balkenWeg; o.dv = p.dvHinzu; o.dvAus = !p.dvHinzu; o.tonWahl = p.ton; o.untertitelWahl = p.untertitel
        o.sprachen = werte.sprachen; o.sonstStandard = werte.sonstStandard; o.zusatz = werte.zusatz
        o.zielErsetzen = e.zielErsetzen
        o.segmenteAuto = true
        o.tempBasis = AppModell.tempBasis
        let z = zielDatei(e)
        o.ziel = z.path
        k.optionen = o
        do {
            let p = try k.planen(f, o)
            k.setzePlan(p)
            e.stufe = o.stufe
            e.info = FilmInfo(f, p, e.name)
            e.staerke = p.staerke; e.zielGroesse = (p.zielW, p.zielH); e.dvPlan = p.dvErzeugen; e.zielDatei = z
            e.schaetzBilder = Int(f.dauer * (Bruch.wert(f.fps) ?? 24)); e.klasse = f.klasse
        } catch {
            var f = VTFehler.aus(error); f.schritt = .analyse
            e.stand = .problem(Problem.aus(f, erhalten: .nichts, speicher: e.quelleSpeicher?.name))
        }
    }

    func zielDatei(_ e: Eintrag) -> URL {
        let ordner = zielOrdner ?? e.quelle.deletingLastPathComponent()
        // isDirectory angeben: sonst fragt Foundation den Speicher (lstat) - auf einer haengenden Freigabe blockiert das das
        // Fenster (gemessen 11.12. mit eingefrorenem SMB-Testserver: "Alle starten" stand, bis der Server wieder antwortete)
        return ordner.appendingPathComponent(e.zielName ?? Platz.passenderName(e.quelle.deletingPathExtension().lastPathComponent, werte.zusatz + ".mkv"), isDirectory: false)
    }

    /// Hinweise aus dem letzten Stand der Hintergrundpruefung (Datei gibt es schon -> Frage; Zielordner nicht erreichbar oder
    /// schreibgeschuetzt -> beim Start uebersprungen; FAT32 -> nur Warnung); stoesst eine neue Pruefung an. Zwei Filme mit
    /// gleichem Zielnamen brauchen keine eigene Regel: der erste wird geschrieben, beim zweiten verweigert macOS
    /// das Ueberschreiben und die App fragt (bis 1.3.1: Markierung "doppelt", beim Start uebersprungen).
    public func pruefeZiele(neuPruefen: Bool = true) {
        for e in liste where !e.stand.erledigt {
            guard let z = e.zielDatei else { e.zielHinweis = nil; e.zielWarnung = nil; continue }
            let ordner = z.deletingLastPathComponent().path
            let wartet = !e.stand.laeuft && e.stand != .kodiert && e.stand != .vorbereitet
            e.zielHinweisArt = .zielVorhanden
            if wartet && zielpruefung.vorhanden.contains(z.path) && !e.zielErsetzen {
                e.zielHinweis = String(localized: "\(z.lastPathComponent) gibt es dort schon")
            } else if wartet, let zp = zielpruefung.problem[ordner], zp == .nichtErreichbar || zp == .schreibgeschuetzt {
                let name = zielpruefung.speicher[ordner]?.name ?? z.deletingLastPathComponent().lastPathComponent
                e.zielHinweisArt = zp == .schreibgeschuetzt ? .zielUngeeignet : .nichtErreichbar
                e.zielHinweis = zp == .schreibgeschuetzt ? String(localized: "Zielordner auf „\(name)“ ist schreibgeschützt")
                    : String(localized: "Zielordner „\(z.deletingLastPathComponent().lastPathComponent)“ ist nicht erreichbar")
            } else {
                e.zielHinweis = nil
            }
            if let sp = zielpruefung.speicher[ordner] {
                e.zielSpeicher = sp
                e.zielWarnung = sp.fat32 ? String(localized: "„\(sp.name)“ ist FAT32: Dateien über 4 GB passen dort nicht") : nil
            }
        }
        if neuPruefen { zieleImHintergrundPruefen() }
    }

    func zieleImHintergrundPruefen() {
        var dateien: [String: [String]] = [:]
        for e in liste where !e.stand.erledigt { if let z = e.zielDatei { dateien[z.deletingLastPathComponent().path, default: []].append(z.path) } }
        zielpruefung.pruefen(dateien) { [weak self] nochmal in
            self?.pruefeZiele(neuPruefen: false)
            self?.planeWeiter()
            if nochmal { self?.zieleImHintergrundPruefen() }
        }
    }

    /// Zielordner neu fragen; bis die Antwort da ist, beginnt kein Film dieses Ordners
    func zieleFrischPruefen(_ ordner: String? = nil) {
        zielpruefung.verwerfen(ordner)
        pruefeZiele()
    }

    /// Ziel dieses Films seit dem Start frisch geprueft?
    func zielFrisch(_ e: Eintrag) -> Bool { e.zielDatei.map { zielpruefung.istFrisch($0.deletingLastPathComponent().path) } ?? false }

    /// Anderer Zielordner: "Ersetzen"/"Beide behalten" galten fuer eine Datei im alten Ordner - dort nicht weiter gelten lassen,
    /// sonst wuerde eine gleichnamige Datei im neuen Ordner ohne Frage ersetzt (die Frage kommt dann neu)
    func zielEntscheidungenZuruecksetzen() {
        for e in liste where !e.stand.laeuft { e.zielErsetzen = false; e.zielName = nil; e.zielFrageAus = false }
    }

    public func zielDatei() -> URL? { gewaehlt?.zielDatei }

    public func zielWaehlen() {
        let p = NSOpenPanel()
        p.canChooseFiles = false; p.canChooseDirectories = true; p.canCreateDirectories = true
        p.prompt = String(localized: "Wählen"); p.message = String(localized: "Zielordner für die fertigen Filme")
        if p.runModal() == .OK, let u = p.url { zielGewaehlt(u) }
    }

    /// Haken gesetzt: der neu gewaehlte Ordner wird der Standard (bis 1.3.2 verschwand der Haken, der alte Standard kam beim
    /// naechsten Start zurueck)
    public func zielGewaehlt(_ u: URL) {
        zielOrdner = u
        if alsStandard { UserDefaults.standard.set(u.path, forKey: standardSchluessel) }
        planeAlle(); speichern()
    }

    /// Gemerkt wird genau, was angezeigt ist: der Zielordner oder "neben der Quelle" ("")
    public func standardSetzen(_ an: Bool) {
        alsStandard = an
        if an { UserDefaults.standard.set(zielOrdner?.path ?? "", forKey: standardSchluessel) }
        else { UserDefaults.standard.removeObject(forKey: standardSchluessel) }
    }

    /// Eintraege, die "Alle starten" wirklich kodiert
    /// (Hinweise "Zielordner nicht erreichbar/schreibgeschuetzt" sperren nicht: beim Start wird frisch geprueft; nur eine
    /// vorhandene Zieldatei braucht vorher eine Antwort)
    public var startbar: [Eintrag] { liste.filter { $0.stand == .bereit && ($0.zielHinweis == nil || $0.zielHinweisArt != .zielVorhanden) } }
}
