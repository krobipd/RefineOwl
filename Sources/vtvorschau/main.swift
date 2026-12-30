// vtvorschau - rendert die Ansichten der App mit Beispieldaten als PNG (Layout-Pruefung ohne Bildschirm, 07.12.).
// Aufruf: vtvorschau <ausgabeordner>. Glas-Effekte und Fensterrahmen erscheinen dabei nicht.
import SwiftUI
import AppKit
import VTCore
import VTOberflaeche

let args = CommandLine.arguments
// --icon <symbol.svg> <datei.png>: App-Symbol 1024x1024 aus der SVG-Datei rendern (Bau der App)
if args.count > 3 && args[1] == "--icon" {
    guard let bild = NSImage(contentsOfFile: args[2]), let r = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1024, pixelsHigh: 1024, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { print("FEHLER: \(args[2])"); exit(1) }
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: r); NSGraphicsContext.current?.imageInterpolation = .high
    bild.draw(in: NSRect(x: 0, y: 0, width: 1024, height: 1024))
    do { try r.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: args[3])); print("Symbol: \(args[3])") } catch { print("FEHLER: \(error)"); exit(1) }
    exit(0)
}

// --lauf <quelle> <zielordner> [--abbrechen | --abbrechen-tempo]: echter Ablauf der App ohne Fenster (Analyse -> Kodieren -> Fertig
//   bzw. Abbruch beim Kodieren / mitten in der Tempo-Messung), Zustaende ausgeben
if args.count > 3 && args[1] == "--lauf" {
    MainActor.assumeIsolated {
        let vtenc = URL(fileURLWithPath: args[0]).resolvingSymlinksInPath().deletingLastPathComponent().appendingPathComponent("vtenc").path
        let m = AppModell(vtenc: vtenc)
        func warte(_ bis: () -> Bool, _ max: Double) { let t0 = Date(); while !bis() && Date().timeIntervalSince(t0) < max { RunLoop.main.run(until: Date().addingTimeInterval(0.2)) } }
        m.pruefen(); print("Zustand nach Pruefung: \(m.zustand)")
        m.zielOrdner = URL(fileURLWithPath: args[3])
        m.hinzufuegen([URL(fileURLWithPath: args[2])])
        warte({ m.zustand != .analysiere && m.zustand != .bereit }, 600)
        print("Zustand nach Analyse: \(m.zustand) \(m.fehlerText)")
        guard m.zustand == .auswahl, let e = m.gewaehlt, let i = e.info else { exit(1) }
        print("Info: \(i.aufloesung) | \(i.formate.map { $0.0 }.joined(separator: ", ")) | \(i.dauer) | Ton \(i.tonText) | UT \(i.untertitelText)")
        print("Balken \(i.balken) -> \(e.zielGroesse) | DV-Haekchen \(i.dvAnzeigen) (\(e.dvPlan?.rawValue ?? "-")) | Staerke \(e.staerke) | Ziel \(m.zielDatei()?.path ?? "")")
        if args.count > 4 && (args[4] == "--abbrechen" || args[4] == "--abbrechen-tempo") {
            m.alleStarten()
            warte({ m.lauf.schritt != nil || m.zustand != .kodiere }, 60)
            print("Schrittliste: " + m.lauf.schritte.map { $0.1 }.joined(separator: " | "))
            if args[4] == "--abbrechen-tempo" {   // mitten in der Tempo-Messung (nach der ersten Probe)
                warte({ (m.lauf.schritt == .tempo && m.lauf.schrittAnteil > 0.1) || m.zustand != .kodiere }, 600)
            } else {
                warte({ (m.lauf.schritt == .kodieren && m.lauf.bilder > 200) || m.zustand != .kodiere }, 600)
            }
            if m.zustand != .kodiere { print("Lauf endete vorher: \(m.zustand) \(m.fehlerText)"); exit(1) }
            print("breche ab bei Schritt \(String(describing: m.lauf.schritt)), Bild \(m.lauf.bilder)")
            m.abbrechen()
            warte({ m.zustand != .kodiere }, 120)
            print("Zustand nach Abbruch: \(m.zustand), Eintrag \(e.stand)")
            exit(m.zustand == .auswahl && e.stand == .bereit ? 0 : 1)
        }
        speichern("lauf-auswahl", m)
        m.alleStarten()
        warte({ m.lauf.schritt != nil || m.zustand != .kodiere }, 60)
        print("Schrittliste: " + m.lauf.schritte.map { $0.1 }.joined(separator: " | "))
        var gesehen: [String] = []
        var letzte = Date.distantPast, gerendert = false, sperreGeprueft = false
        warte({
            if let s = m.lauf.schritt, gesehen.last != "\(s)" { gesehen.append("\(s)") }
            if Date().timeIntervalSince(letzte) >= 5 {
                letzte = Date(); let l = m.lauf
                print(String(format: "Schritt %d %3.0f%% | Bild %d/%d %.1f fps | Abschnitte %d | gesamt %3.0f%% | rest %.0f s | fertig %@", l.schritt?.rawValue ?? 0, l.schrittAnteil * 100,
                             l.bilder, l.gesamt, l.fps, l.abschnitte, l.gesamtAnteil * 100, l.verbleibend, l.fertigUm.formatted(date: .omitted, time: .shortened)))
                if !gerendert && l.schritt == .kodieren && l.bilder > 300 { gerendert = true; speichern("lauf-status", m) }
                if !sperreGeprueft && l.schritt == .kodieren {
                    sperreGeprueft = true
                    print("Ruhezustands-Sperre: " + sperre())
                }
            }
            return m.zustand != .kodiere
        }, 7200)
        print("Schritte gemeldet: " + gesehen.joined(separator: " > "))
        print("Ende: \(m.zustand) \(e.ergebnisZiel?.path ?? "") \(e.ergebnisBytes) Bytes \(Int(e.ergebnisSekunden)) s \(m.fehlerText)")
        speichern("lauf-ende", m)
        exit(m.zustand == .fertig ? 0 : 1)
    }
}

/// Ereignisschleife kurz laufen lassen (Hintergrundpruefungen der App abwarten)
@MainActor func warteKurz(_ sek: Double) { RunLoop.main.run(until: Date().addingTimeInterval(sek)) }

/// Testhilfe: Befehl per /bin/sh ausfuehren, Ausgabe zeigen
func shell(_ befehl: String) {
    let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/sh"); p.arguments = ["-c", befehl]
    try? p.run(); p.waitUntilExit()
}

/// Testhilfe: Befehl per /bin/sh ausfuehren, Ausgabe zurueckgeben
func shellAusgabe(_ befehl: String) -> String {
    let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/sh"); p.arguments = ["-c", befehl]
    let o = Pipe(); p.standardOutput = o; try? p.run()
    let d = (try? o.fileHandleForReading.readToEnd()) ?? Data(); p.waitUntilExit()
    return String(decoding: d, as: UTF8.self)
}

/// Zeile der Ruhezustands-Sperre dieses Prozesses aus pmset (oder KEINE)
func sperre() -> String {
    let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/pmset"); p.arguments = ["-g", "assertions"]
    let o = Pipe(); p.standardOutput = o; try? p.run(); p.waitUntilExit()
    let t = String(decoding: o.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    return t.split(separator: "\n").filter { $0.contains("vtvorschau") }.map { $0.trimmingCharacters(in: .whitespaces) }.first ?? "KEINE"
}

// --stapel <zielordner> <quelle>... [--abbrechen-bei-ueberlappung | --anhalten-bei-2 | --neu-laden] [--stufe aus|auto|...]
//   [--sofort] (starten, sobald der erste analysiert ist) [--hinzu <datei>] (waehrend des Laufs hinzufuegen)
//   [--entfernen-letzten] [--verschieben] (letzten an Platz 2) [--quelle-weg] (Quelle des letzten verschwindet -> Halt):
//   Liste ohne Fenster wie in der App. Gibt jede Standaenderung mit Zeit aus und belegt, ob Einlesen/Abschluss neben dem
//   Kodieren lief (UEBERLAPPUNG). Tests nur mit Samples.
// --fehlertabelle: Einteilung der Speicherfehler (Tabelle Speicherfehler) fuer alle Fehlercodes, mit dem Text von macOS (T5 1.3.1)
// --rpuinfo-test: Auslesen der dovi_tool-Zusammenfassung (geaenderte Ausgabe -> Meldung statt Absturz)
if args.count > 1 && args[1] == "--rpuinfo-test" {
    let texte = ["Summary:\n  Frames: 24\n  Profile: 8\n  L5 offsets: top=0, bottom=0, left=0, right=0",
                 "Summary:\n  Frames: 24\n  Profile: 7 (FEL)",
                 "Summary:\n  Bilder 24\n  Profil 8",
                 "Frames\nProfile"]
    for t in texte {
        do { let r = try Kodierer.rpuInfoAus(t); print("ok: Bilder \(r.bilder), Profil \(r.profil), L5 \(r.l5)") }
        catch { print("Meldung: \((error as? VTFehler)?.art.rawValue ?? "?") - \(error)") }
    }
    exit(0)
}

// --lecktest <film> <zielordner>: Film kodieren, Fertig-Ansicht schliessen, noch einen hinzufuegen und entfernen - danach darf kein Eintrag mehr im
//   Speicher sein (bis 1.8.0 hielt der Fortschritts-Meldeweg jeden Film samt Vorschaubild bis zum Beenden fest)
if args.count > 3 && args[1] == "--lecktest" {
    MainActor.assumeIsolated {
        guard Testschalter.wert("DATEN") != nil else { print("nur mit VT_TEST_DATEN"); exit(1) }
        let vtenc = URL(fileURLWithPath: args[0]).resolvingSymlinksInPath().deletingLastPathComponent().appendingPathComponent("vtenc").path
        let m = AppModell(vtenc: vtenc)
        @MainActor func warte(_ bis: @MainActor () -> Bool) { let t0 = Date(); while !bis() && Date().timeIntervalSince(t0) < 60 { autoreleasepool { _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.2)) } } }
        m.pruefen(); m.zielOrdner = URL(fileURLWithPath: args[3])
        weak var kodiert: Eintrag?, entfernt: Eintrag?
        @MainActor func hinzu() { m.hinzufuegen([URL(fileURLWithPath: args[2])]); warte { m.zustand == .auswahl || m.zustand == .fehler } }
        hinzu(); kodiert = m.liste.first
        m.alleStarten(); warte { m.zustand == .fertig || m.zustand == .fehler }
        let fertig = m.zustand == .fertig
        m.schliessen(); warte { kodiert == nil }
        hinzu(); entfernt = m.liste.first
        let analysiert = entfernt?.info != nil
        if let e = m.liste.first { m.entfernen(e) }
        warte { entfernt == nil }
        print("kodiert \(fertig ? "ja" : "nein: " + m.fehlerText), danach \(kodiert == nil ? "freigegeben" : "noch im Speicher") | analysiert \(analysiert ? "ja" : "nein"), danach \(entfernt == nil ? "freigegeben" : "noch im Speicher")")
        exit(fertig && analysiert && kodiert == nil && entfernt == nil ? 0 : 1)
    }
}

// --entfernentest <stand> <zielordner> <quelle>...: Liste laufen lassen und den ersten Film, der <stand> erreicht (einlesen, vorbereitet, kodieren,
//   abschluss, verschieben), aus der Liste nehmen - nur er darf stoppen. "alle": jeden, sobald er kodiert (die Liste wird leer);
//   "abbrechen": direkt danach die ganze Liste abbrechen
if args.count > 4 && args[1] == "--entfernentest" {
    MainActor.assumeIsolated {
        guard Testschalter.wert("DATEN") != nil else { print("nur mit VT_TEST_DATEN"); exit(1) }
        let m = AppModell(vtenc: URL(fileURLWithPath: args[0]).resolvingSymlinksInPath().deletingLastPathComponent().appendingPathComponent("vtenc").path)
        func warte(_ max: Double, _ bis: () -> Bool) { let t0 = Date(); while !bis() && Date().timeIntervalSince(t0) < max { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) } }
        m.pruefen(); m.zielOrdner = URL(fileURLWithPath: args[3], isDirectory: true); m.werte.quelleInPapierkorb = false
        for a in Aufloesung.allCases { m.stufeSetzen(.stark, a) }
        m.hinzufuegen(args[4...].map { URL(fileURLWithPath: $0, isDirectory: false) })
        warte(20) { m.liste.count == args.count - 4 }; warte(120) { !m.liste.contains { $0.stand == .analyse } }; warte(3) { false }
        m.alleStarten(); warte(20) { m.zustand == .kodiere }
        let wann = args[2]; var weg: [Eintrag] = [], seit = Date(), dauer = 0.0
        warte(300) {
            if let e = weg.last, dauer == 0, !m.liste.contains(where: { $0.id == e.id }) { dauer = Date().timeIntervalSince(seit) }
            if weg.isEmpty || wann == "alle", let e = m.liste.first(where: { e in
                guard !e.wirdEntfernt else { return false }
                switch wann {
                case "verschieben": return e.stand == .abschluss && e.lauf.schritt == .verschieben
                case "alle", "abbrechen": return e.stand == .kodieren && e.lauf.bilder > 0
                default: return "\(e.stand)" == wann && (wann != "kodieren" || e.lauf.bilder > 0)
                }
            }) {
                m.entfernenMitFrage(e)
                print("nehme heraus: \(e.name) bei \(e.stand), Frage \(m.entfernenFrageID == e.id ? "ja" : "nein")")
                m.entfernenFrageID = nil; seit = Date(); weg.append(e); m.entfernen(e)
                if wann == "abbrechen" { m.abbrechen() }
            }
            return m.zustand != .kodiere
        }
        warte(1) { false }
        print("entfernt nach \(String(format: "%.1f", dauer)) s")
        print("ERGEBNIS weg \(weg.count) | Liste \(m.liste.map { "\($0.name)=\($0.stand.istProblem ? "problem" : "\($0.stand)")" }.joined(separator: " ")) | \(m.zustand) | Zwischen \(((try? FileManager.default.contentsOfDirectory(atPath: AppModell.tempBasis)) ?? []).count)")
        exit(0)
    }
}

// --presettest: Presets, Abweichungen, Sprachen, Zusatz und Papierkorb am Modell pruefen (1.5.0), ohne Fenster und ohne Kodieren. Nur mit VT_TEST_DATEN.
if args.count > 1 && args[1] == "--presettest" {
    MainActor.assumeIsolated {
        guard Testschalter.wert("DATEN") != nil else { print("nur mit VT_TEST_DATEN"); exit(1) }
        var gut = 0, schlecht = 0
        func p(_ was: String, _ ist: String, _ soll: String) { if ist == soll { gut += 1; print("ok    \(was)") } else { schlecht += 1; print("FEHLT \(was): '\(ist)' statt '\(soll)'") } }
        let d = UserDefaults.standard
        func leeren() { for k in ["sprachen", "sonstStandard", "zusatz", "fruehereZusaetze", "zwischenordner", "quelleInPapierkorb", "standardOrdner"] { d.removeObject(forKey: k) } }
        leeren()
        @MainActor func film(_ n: String, _ w: Int, _ h: Int) -> Eintrag {
            let e = Eintrag(quelle: URL(fileURLWithPath: "/tmp/\(n).mkv", isDirectory: false)); e.stand = .bereit
            e.info = FilmInfo(dateiName: n, aufloesung: "", formate: [], dauer: "", tonText: "", untertitelText: "", balken: Raender(), quellW: w, quellH: h, dvAnzeigen: false, dvMoeglich: false, hdr10plus: false, rauschIndex: nil, klasse1080: w <= 1920)
            return e
        }
        for (w, h, s) in [(3840, 2160, "4K"), (3840, 1600, "4K"), (4096, 1716, "4K"), (1920, 1080, "Full HD"), (1920, 800, "Full HD"), (1440, 1080, "Full HD"), (1280, 720, "720p"), (1280, 534, "720p"), (960, 720, "720p"), (720, 576, "SD"), (720, 480, "SD"), (1024, 576, "SD"), (1080, 1920, "4K")] {
            p("Stufe \(w)x\(h)", Aufloesung(w, h).name, s)
        }
        let m = AppModell(vtenc: "/usr/bin/true")
        p("4K Standard", "\(m.einstellung(.uhd).id) \(m.einstellung(.uhd).qualitaet)", "standard-4k 68")
        p("Full HD Standard", "\(m.einstellung(.fullHD).id) \(m.einstellung(.fullHD).qualitaet)", "standard-1080 43")
        p("720p ohne eigenes -> Full HD", m.einstellung(.hd).id, "standard-1080"); p("SD ohne eigenes -> Full HD", m.einstellung(.sd).id, "standard-1080")
        p("festes nicht aenderbar", { var x = Preset.standard4K; x.qualitaet = 30; m.presetSichern(x); return "\(m.einstellung(.uhd).qualitaet)" }(), "68")
        var a = m.presetDuplizieren(Preset.standardFullHD), b = m.presetDuplizieren(Preset.standardFullHD)
        p("Name Kopie", a.name, "Standard Full HD Kopie"); p("Name zweite Kopie", b.name, "Standard Full HD Kopie 2")
        p("Duplizieren aendert die Wahl nicht", m.einstellung(.fullHD).id, "standard-1080")
        a.aufloesung = .hd; a.qualitaet = 55; a.name = "720er"; m.presetSichern(a)
        p("eigenes 720p gilt sofort fuer 720p", "\(m.einstellung(.hd).name) \(m.einstellung(.hd).qualitaet)", "720er 55"); p("SD nimmt jetzt das 720p-Preset", m.einstellung(.sd).name, "720er")
        b.name = "720er"; m.presetSichern(b); p("doppelter Name: alter bleibt", m.presets.first { $0.id == b.id }!.name, "Standard Full HD Kopie 2")
        b.name = "  "; m.presetSichern(b); p("leerer Name: alter bleibt", m.presets.first { $0.id == b.id }!.name, "Standard Full HD Kopie 2")
        m.presetWaehlen(b.id, .fullHD); p("gewaehlt", m.einstellung(.fullHD).id, b.id)
        let m2 = AppModell(vtenc: "/usr/bin/true"); p("nach Neustart gemerkt", "\(m2.presets.count) \(m2.einstellung(.fullHD).id == b.id) \(m2.einstellung(.sd).name)", "4 true 720er")
        // Liste mit drei Aufloesungen
        m.liste = [film("a", 3840, 2160), film("b", 1920, 1080), film("c", 1920, 800), film("d", 720, 576)]
        p("Gruppen", m.gruppen.map { "\($0.aufloesung.name)=\($0.anzahl)" }.joined(separator: " "), "4K=1 Full HD=2 720p=1")
        p("Ansicht folgt dem gewaehlten Film", m.ansicht.name, "4K"); m.auswahlID = m.liste[1].id; p("Ansicht Full HD", m.ansicht.name, "Full HD")
        m.ansicht = .hd; p("Ansicht angetippt", m.ansicht.name, "720p")
        m.stufe = .stark; p("Abweichung nur 720p", "\(m.einstellung(.hd).stufe) \(m.einstellung(.sd).stufe) \(m.einstellung(.uhd).stufe) \(m.geaendert(.hd)) \(m.geaendert(.uhd))", "stark stark auto true false")
        p("Preset selbst unveraendert", "\(m.gewaehltesPreset(.hd).stufe)", "auto"); m.stufe = .auto; p("zurueckgestellt = keine Abweichung", "\(m.geaendert(.hd))", "false")
        m.balkenWeg = false; m.dvHinzu = false; p("zwei Abweichungen", "\(m.einstellung(.hd).balkenWeg) \(m.einstellung(.hd).dvHinzu)", "false false"); m.presetZuruecksetzen(.hd); p("Zuruecksetzen", "\(m.geaendert(.hd)) \(m.balkenWeg)", "false true")
        m.stufe = .aus; m.presetWaehlen(m.gewaehltesPreset(.hd).id, .hd); p("Preset neu gewaehlt: Abweichung weg", "\(m.geaendert(.hd))", "false")
        m.presetLoeschen(b.id); p("gewaehltes geloescht -> Standard", m.einstellung(.fullHD).id, "standard-1080")
        a.aufloesung = .uhd; m.presetSichern(a); p("Aufloesung geaendert: 720p wieder Full HD, 4K bleibt Standard", "\(m.einstellung(.hd).id) \(m.einstellung(.uhd).id)", "standard-1080 standard-4k")
        m.presetLoeschen(Preset.standard4K.id); p("festes nicht loeschbar", "\(m.presets.contains { $0.id == "standard-4k" })", "true")
        // unlesbare Presets-Datei: beiseite gelegt, App laeuft mit den festen
        try? "kaputt".write(to: Ablage.daten.appendingPathComponent("presets.json"), atomically: true, encoding: .utf8)
        let m3 = AppModell(vtenc: "/usr/bin/true"); p("kaputte presets.json", "\(m3.presets.count) \(FileManager.default.fileExists(atPath: Ablage.daten.appendingPathComponent("presets.unlesbar.json").path))", "2 true")
        // Einstellungen
        p("erster Start: Sprache des Mac, Zusatz _refined", "\(m3.werte.sprachen.count) \(m3.werte.zusatz) \(m3.werte.sonstStandard) \(m3.werte.quelleInPapierkorb)", "1 _refined false false")
        m3.zusatzSetzen("_neu/:x"); p("Zusatz ohne verbotene Zeichen", m3.werte.zusatz, "_neux"); m3.zusatzSetzen(""); m3.zusatzSetzen("_2")
        let m4 = AppModell(vtenc: "/usr/bin/true"); p("Zusaetze gemerkt", "\(m4.werte.zusatz) \(m4.werte.fruehereZusaetze)", "_2 [\"_refined\", \"_neux\"]")
        // Ordner: MKV, MP4, M4V; ohne Samples und eigene Ergebnisse
        let o = Ablage.daten.appendingPathComponent("ordner"); try? FileManager.default.createDirectory(at: o.appendingPathComponent("sample"), withIntermediateDirectories: true)
        for n in ["b.mkv", "a.mp4", "c.M4V", "d_2.mkv", "e_refined.mkv", "f_NEUX.mkv", "g-sample.mkv", "sample/h.mkv", "i.avi", "j_2.mp4", "k.txt"] { FileManager.default.createFile(atPath: o.appendingPathComponent(n).path, contents: Data()) }
        p("Ordner einlesen", AppModell.filmeSuchen([o], m4.werte).map { $0.lastPathComponent }.joined(separator: " "), "a.mp4 b.mkv c.M4V j_2.mp4")
        // Papierkorb
        let q = o.appendingPathComponent("b.mkv"), z = o.appendingPathComponent("a.mp4"), link = o.appendingPathComponent("b2.mkv")
        try? FileManager.default.linkItem(at: q, to: link)
        p("dieselbe Datei erkannt (Pfad, zweiter Name)", "\(AppModell.dieselbeDatei(q, q)) \(AppModell.dieselbeDatei(q, link)) \(AppModell.dieselbeDatei(q, z))", "true true false")
        @MainActor func weg(_ an: Bool, _ quelle: URL, _ ziel: URL) -> Eintrag { m4.werte.quelleInPapierkorb = an; let e = Eintrag(quelle: quelle); e.ergebnisZiel = ziel; m4.quelleWegraeumen(e); warteKurz(1.5); return e }
        let fm = FileManager.default
        _ = weg(false, z, q); p("Papierkorb aus: Quelle bleibt", "\(fm.fileExists(atPath: z.path))", "true")
        _ = weg(true, q, q); p("Quelle = Ergebnis: bleibt", "\(fm.fileExists(atPath: q.path))", "true")
        let pk = o.appendingPathComponent("refineowl-papierkorbtest.mkv"); fm.createFile(atPath: pk.path, contents: Data())
        let e = weg(true, pk, q); p("Papierkorb an: Quelle weg", "\(fm.fileExists(atPath: pk.path)) \(e.quelleBlieb)", "false false")
        let trash = fm.urls(for: .trashDirectory, in: .userDomainMask)[0].appendingPathComponent("refineowl-papierkorbtest.mkv"); try? fm.removeItem(at: trash)
        let e5 = weg(true, URL(fileURLWithPath: "/dev/null"), q); p("Papierkorb unmoeglich: Zeile sagt es", "\(e5.quelleBlieb)", "true")
        // Beenden (1.6.0): fragen nur, wenn etwas verloren ginge
        let q1 = film("q1", 1920, 1080), q2 = film("q2", 1920, 1080)
        m4.liste = [q1, q2]; m4.zustand = .kodiere; m4.stapel = .laeuft; q1.stand = .kodieren
        p("Beenden beim Kodieren: Frage", "\(m4.verlustBeimBeenden.map { "\($0)" } ?? "keine")", "laeuft")
        q1.stand = .fertig; m4.stapel = .angehalten("Test")
        p("Beenden angehalten: keine Frage", "\(m4.verlustBeimBeenden.map { "\($0)" } ?? "keine") \(m4.ruhtAngehalten)", "keine true")
        q2.stand = .vorbereitet; p("angehalten, naechster vorab eingelesen: keine Frage", "\(m4.verlustBeimBeenden.map { "\($0)" } ?? "keine")", "keine")
        q2.stand = .kodiert; p("kodiert, nicht zusammengesetzt: Frage", "\(m4.verlustBeimBeenden.map { "\($0)" } ?? "keine")", "kodiert(\"q2.mkv\")")
        q2.stand = .einlesen; p("angehalten, ein Teil laeuft noch", "\(m4.ruhtAngehalten) \(m4.verlustBeimBeenden.map { "\($0)" } ?? "keine")", "false laeuft")
        q2.stand = .bereit; m4.abbrechen(); p("Beenden angehalten: Liste bleibt", "\(m4.zustand) \(q1.stand) \(q2.stand)", "auswahl fertig bereit")
        m4.liste = []; m4.zustand = .installiere; p("Beenden bei Installation: Frage", "\(m4.verlustBeimBeenden.map { "\($0)" } ?? "keine")", "installation"); m4.zustand = .bereit
        // Tempo-Liste (1.6.0): eigene Messung vor Liste, "Neu messen" vor Liste, kaputte Fassung aendert nichts
        let chip = Tempospeicher.chip
        @MainActor func gilt() -> String { Tempospeicher.geltend().map { t in if case .gemessenAm = t.herkunft { return "\(t.abschnitte) gemessen" }; return "\(t.abschnitte) \(t.herkunft)" } ?? "messen" }
        p("ohne Liste und Messung", gilt(), "messen")
        p("Liste lesbar", "\(TempoListe.merken(Data("{\"format\":1,\"chips\":{\"\(chip)\":{\"sections\":3,\"fps\":{\"1\":1.5},\"neu\":true}}}".utf8))) \(gilt())", "true 3 tempoListe")
        for (was, t) in [("kaputt", "{"), ("anderes Format", "{\"format\":2,\"chips\":{}}"), ("Unsinn", "{\"format\":1,\"chips\":{\"x\":{\"sections\":99}}}"), ("HTML", "<html>")] {
            p("Liste \(was): alte gilt weiter", "\(TempoListe.merken(Data(t.utf8))) \(gilt())", "false 3 tempoListe")
        }
        p("Liste gemerkt", "\(FileManager.default.fileExists(atPath: Ablage.daten.appendingPathComponent("chips.json").path))", "true")
        try? Tempospeicher.vergessen(); p("Neu messen: Liste gilt nicht", gilt(), "messen")
        try? Tempospeicher.schreiben(TempoMessung(chip: chip, macos: macOSHauptversion(), abschnitte: 2, fps: ["1": 40.3, "2": 48.9, "3": 49.5, "4": 51.1], datum: Date(), bild: "3840x1600"))
        p("eigene Messung vor Liste", gilt(), "2 gemessen")
        var neuerChip = TempoMessung(chip: "Apple M9 Max", macos: 27, abschnitte: 2, fps: ["1": 40.26, "2": 48.94, "3": 49.5, "4": 51.1], datum: Date(), bild: "3840x1600")
        p("neuer Chip meldbar", "\(TempoListe.meldbar(neuerChip) != nil)", "true")
        let adresse = TempoListe.meldeAdresse(neuerChip).absoluteString
        p("Adresse", "\(adresse.hasPrefix("https://github.com/krobipd/RefineOwl/issues/new?title=Chip:%20Apple%20M9%20Max&body=")) \(adresse.removingPercentEncoding!.contains("\"1\" : 40.3")) \(adresse.count < 2000)", "true true true")
        print("ISSUE \(URLComponents(string: adresse)!.queryItems![1].value!.replacingOccurrences(of: "\n", with: "\\n"))")
        neuerChip.chip = "Apple M1 (Virtual)"; p("virtuelle Maschine nicht meldbar", "\(TempoListe.meldbar(neuerChip) != nil)", "false")
        neuerChip.chip = chip; p("bekannter Chip nicht meldbar", "\(TempoListe.meldbar(neuerChip) != nil)", "false")
        leeren()
        print("== \(gut) ok, \(schlecht) fehlen"); exit(schlecht == 0 ? 0 : 1)
    }
}

// --modelltest: Pruefung P7 (1.4.0) ohne Fenster - Schliessen (A10), Standardordner (A11), Abbrechen in der Zielfrage (C1),
// Aus der Liste nehmen ohne Zwischenstand (C5)
if args.count > 1 && args[1] == "--modelltest" {
    MainActor.assumeIsolated {
        let m = AppModell(vtenc: "/usr/bin/true")
        let a = Eintrag(quelle: URL(fileURLWithPath: "/tmp/fertig.mkv", isDirectory: false)); a.stand = .fertig
        let b = Eintrag(quelle: URL(fileURLWithPath: "/tmp/problem.mkv", isDirectory: false)); b.stand = .problem(Problem(art: .programm, titel: "Test"))
        m.liste = [a, b]; m.zustand = .fertig
        m.schliessen()
        print("A10 Schliessen: Liste \(m.liste.map { $0.name }) | Zustand \(m.zustand) | gewaehlt \(m.gewaehlt?.name ?? "-")")
        m.zielOrdner = nil; m.standardSetzen(true)
        print("A11 Haken bei 'neben der Quelle' gemerkt als: \"\(UserDefaults.standard.string(forKey: "standardOrdner") ?? "nil")\"")
        let m1 = AppModell(vtenc: "/usr/bin/true"); print("A11 neuer Start: Ziel \(m1.zielOrdner?.path ?? "neben der Quelle") | Haken \(m1.alsStandard)")
        m.zielGewaehlt(URL(fileURLWithPath: "/tmp/ordnerX", isDirectory: true))
        print("A11 anderer Ordner mit Haken: gemerkt \(UserDefaults.standard.string(forKey: "standardOrdner") ?? "nil") | Haken \(m.alsStandard)")
        let m2 = AppModell(vtenc: "/usr/bin/true"); print("A11 neuer Start: Ziel \(m2.zielOrdner?.path ?? "neben der Quelle") | Haken \(m2.alsStandard)")
        m.standardSetzen(false)
        let c = Eintrag(quelle: URL(fileURLWithPath: "/tmp/frage.mkv", isDirectory: false))
        c.stand = .problem(Problem(art: .zielVorhanden, titel: "Zieldatei gibt es schon"))
        m.liste = [c]; m.problemBlattID = c.id
        print("C1 Knoepfe: \(m.aktionen(c).map { "\($0)" }.joined(separator: ", "))")
        m.ausfuehren(.zielAbbrechen, c)
        print("C1 nach Abbrechen: noch in der Liste \(m.liste.contains { $0.id == c.id }) | Blatt \(m.problemBlattID == nil ? "zu" : "offen") | Frage aus \(c.zielFrageAus) | Stand \(c.stand.istProblem ? "Problem" : "\(c.stand)")")
        m.entfernenMitFrage(c)
        print("C5 ohne Zwischenstand: entfernt \(!m.liste.contains { $0.id == c.id }) | Rueckfrage \(m.entfernenFrageID != nil)")
    }
    exit(0)
}

if args.count > 1 && args[1] == "--fehlertabelle" {
    for c in [ENXIO, EIO, ENOENT, ENOTCONN, EHOSTDOWN, EHOSTUNREACH, ENETDOWN, ENETUNREACH, ESTALE, ETIMEDOUT, EACCES, ENOSPC, EINVAL] {
        let t = String(cString: strerror(c))
        let ausText = Speicherfehler.art(text: "[in#0 @ 0x1] Error opening input file /Volumes/X/film.mkv: \(t)").map { $0.rawValue } ?? "-"
        let ausCode = Speicherfehler.art(code: c).map { $0.rawValue } ?? "-"
        print("\(c)\t\(t)\tText: \(ausText)\tCode: \(ausCode)\tPlatz voll: \(Speicherfehler.platzVoll(text: "x: " + t))")
    }
    exit(0)
}

if args.count > 3 && args[1] == "--stapel" {
    MainActor.assumeIsolated {
        let vtenc = URL(fileURLWithPath: args[0]).resolvingSymlinksInPath().deletingLastPathComponent().appendingPathComponent("vtenc").path
        let m = AppModell(vtenc: vtenc)
        let schalter = args.filter { $0.hasPrefix("--") }
        var quellen: [URL] = []
        var i = 3
        while i < args.count {
            if ["--stufe", "--hinzu", "--vor-start", "--bei-problem", "--waehrend-analyse", "--abbrechen-bei-schritt", "--ziel-antwort",
                "--zielordner-danach", "--neuer-zielordner", "--nach-ende-fortsetzen", "--zwischenordner", "--angehalten-befehl"].contains(args[i]) { i += 2; continue }
            if args[i] == "--bei-schritt-befehl" { i += 3; continue }
            if !args[i].hasPrefix("--") { quellen.append(URL(fileURLWithPath: args[i])) }
            i += 1
        }
        func warte(_ bis: () -> Bool, _ max: Double) { let t0 = Date(); while !bis() && Date().timeIntervalSince(t0) < max { RunLoop.main.run(until: Date().addingTimeInterval(0.2)) } }
        try? FileManager.default.removeItem(atPath: Ablage.daten.appendingPathComponent("liste-vtvorschau.json").path)
        let t0 = Date()
        func zeit() -> String { String(format: "%6.1f s", Date().timeIntervalSince(t0)) }
        @MainActor func kurz(_ e: Eintrag) -> String { String(e.name.prefix(22)) }
        func standText(_ s: EintragStand) -> String { if let p = s.problem { return "problem(\(p.art.rawValue), \(p.schritt.map { "\($0)" } ?? "-"), fortsetzbar \(p.fortsetzbar): \(p.titel.prefix(80)))" }; return "\(s)" }
        m.pruefen(); print("Zustand nach Pruefung: \(m.zustand)")
        // --zwischenordner <ordner>: wie in den Einstellungen gewaehlt (samt Pruefung); --papierkorb: Quelle danach in den Papierkorb
        if let zi = args.firstIndex(of: "--zwischenordner"), zi + 1 < args.count {
            m.zwischenordnerSetzen(args[zi + 1]); warte({ m.werte.zwischenordner != nil || m.einstellungsMeldung != nil }, 20)
            print("Zwischenordner: \(m.werte.zwischenordner ?? "abgelehnt: " + (m.einstellungsMeldung ?? "?")) -> \(AppModell.tempBasis)")
            if m.werte.zwischenordner == nil { exit(3) }
        }
        m.werte.quelleInPapierkorb = schalter.contains("--papierkorb")
        m.zielOrdner = URL(fileURLWithPath: args[2])
        if let si = args.firstIndex(of: "--stufe"), si + 1 < args.count, let st = Stufe(rawValue: args[si + 1]) { for a in Aufloesung.allCases { m.stufeSetzen(st, a) } }
        m.hinzufuegen(quellen)
        print("Liste: " + m.liste.map { kurz($0) }.joined(separator: " | "))
        warte({ !m.liste.isEmpty }, 60)   // Hinzufuegen laeuft im Hintergrund
        print("Liste: " + m.liste.map { kurz($0) }.joined(separator: " | "))
        // --waehrend-analyse "<befehl>": einmal, sobald eine Analyse ueber 20 % ist (z. B. Laufwerk abhaengen)
        var waehrendErledigt = false
        @MainActor func waehrendAnalyse() {
            // --entfernen-waehrend-analyse: den Film, der gerade analysiert wird, aus der Liste nehmen (die anderen muessen weiterlaufen)
            if !waehrendErledigt, schalter.contains("--entfernen-waehrend-analyse"),
               let e = m.liste.first(where: { $0.stand == .analyse && $0.analyseAnteil >= 0.2 }) {
                waehrendErledigt = true
                print("\(zeit()) entferne waehrend der Analyse: \(kurz(e)) (\(e.analyseText))"); m.entfernen(e)
            }
            if !waehrendErledigt, let wi = args.firstIndex(of: "--waehrend-analyse"), wi + 1 < args.count,
               let e = m.liste.first(where: { $0.stand == .analyse && $0.analyseAnteil >= 0.2 }) {
                waehrendErledigt = true
                print("\(zeit()) waehrend der Analyse (\(kurz(e)): \(e.analyseText), \(Int(e.analyseAnteil * 100)) %): \(args[wi + 1])"); shell(args[wi + 1])
            }
        }
        if schalter.contains("--sofort") { warte({ waehrendAnalyse(); return m.liste.contains { $0.stand == .bereit } }, 900) }
        else { warte({ waehrendAnalyse(); return !m.liste.contains { $0.stand == .analyse } }, 900) }
        print("\(zeit()) Analyse fertig: " + m.liste.map { "\(kurz($0))=\(standText($0.stand))" }.joined(separator: " | "))
        warte({ false }, 3)   // Zielpruefung im Hintergrund abwarten
        for e in m.liste {
            let q: String = e.quelleSpeicher.map { "\($0.name) (\($0.art.rawValue), \($0.dateisystem))" } ?? "-"
            let z: String = e.zielSpeicher.map { "\($0.name) (\($0.art.rawValue), \($0.dateisystem))" } ?? "-"
            let h: String = e.zielHinweis.map { " | HINWEIS: \($0)" } ?? ""
            let w: String = e.zielWarnung.map { " | WARNUNG: \($0)" } ?? ""
            print("   \(kurz(e)): Quelle auf \(q) | Ziel auf \(z)\(h)\(w)")
        }
        // --ziel-antwort ersetzen|beide|abbrechen: Antwort auf die Frage "Zieldatei gibt es schon" (vor dem Start und als Meldung)
        let zielAntwort: ProblemAktion? = args.firstIndex(of: "--ziel-antwort").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
            .flatMap { ["ersetzen": .ersetzen, "beide": .beideBehalten, "abbrechen": .zielAbbrechen][$0] }
        if let a = zielAntwort {
            for e in m.liste where e.zielHinweis != nil && e.zielHinweisArt == .zielVorhanden {
                print("\(zeit()) FRAGE vor dem Start \(kurz(e)): \(e.zielHinweis!) -> \(a)"); m.ausfuehren(a, e)
            }
            warte({ false }, 3)
            // --zielordner-danach <ordner>: nach der Antwort einen anderen Zielordner waehlen -> die Antwort gilt dort nicht
            if let zi = args.firstIndex(of: "--zielordner-danach"), zi + 1 < args.count {
                m.zielOrdner = URL(fileURLWithPath: args[zi + 1], isDirectory: true); m.planeAlle(); warte({ false }, 3)
                print("\(zeit()) anderer Zielordner: \(args[zi + 1])")
            }
            print("\(zeit()) nach der Antwort: " + m.liste.map { "\(kurz($0)) -> \($0.zielDatei?.lastPathComponent ?? "-") ersetzen=\($0.zielErsetzen) hinweis=\($0.zielHinweis ?? "-")" }.joined(separator: " | "))
        }
        // --vor-start "<befehl>": nach der Analyse, vor dem Start (z. B. Laufwerk abhaengen, Testserver einfrieren)
        if let vi = args.firstIndex(of: "--vor-start"), vi + 1 < args.count { print("\(zeit()) vor dem Start: \(args[vi + 1])"); shell(args[vi + 1]) }
        if schalter.contains("--neu-laden") {
            let m2 = AppModell(vtenc: vtenc)
            m2.pruefen()
            print("neu geladen: zustand \(m2.zustand), \(m2.liste.count) Eintraege: " + m2.liste.map { kurz($0) }.joined(separator: " | ")
                  + " | Stufe \(m2.stufe.rawValue), Ziel \(m2.zielOrdner?.path ?? "-")")
            warte({ !m2.liste.contains { $0.stand == .analyse } }, 900)
            print("neu analysiert: " + m2.liste.map { "\(kurz($0))=\(standText($0.stand))" }.joined(separator: " | "))
            m.schliessen()
            print("Liste geleert, Datei da: \(FileManager.default.fileExists(atPath: Ablage.daten.appendingPathComponent("liste-vtvorschau.json").path))")
            exit(0)
        }
        m.alleStarten()
        if m.werte.zwischenordner != nil { warte({ m.zustand == .kodiere || m.meldung != nil }, 20) }
        print("\(zeit()) gestartet: zustand \(m.zustand)\(m.meldung.map { " | MELDUNG: " + $0 } ?? "")")
        if m.meldung != nil { m.werte.zwischenordner = nil; exit(4) }
        if let hi = args.firstIndex(of: "--hinzu"), hi + 1 < args.count {
            m.hinzufuegen([URL(fileURLWithPath: args[hi + 1])]); let n0 = m.liste.count; warte({ m.liste.count > n0 }, 30); print("\(zeit()) hinzugefuegt: \(m.liste.map { kurz($0) }.joined(separator: " | "))")
        }
        if schalter.contains("--entfernen-letzten"), let l = m.liste.last(where: { $0.stand == .bereit || $0.stand == .analyse }) {
            m.entfernen(l); print("\(zeit()) entfernt: \(kurz(l)) -> \(m.liste.map { kurz($0) }.joined(separator: " | "))")
        }
        if schalter.contains("--verschieben"), m.liste.count > 2, let l = m.liste.last {
            m.verschieben(l.id, vor: m.liste[1].id); print("\(zeit()) verschoben: \(m.liste.map { kurz($0) }.joined(separator: " | "))")
        }
        var wegPfad: String? = nil
        if schalter.contains("--quelle-weg"), let l = m.liste.last {
            wegPfad = l.quelle.path
            try? FileManager.default.moveItem(atPath: l.quelle.path, toPath: l.quelle.path + ".weg")
            print("\(zeit()) Quelle weg: \(kurz(l))")
        }
        var vorher: [UUID: String] = [:]
        var ueberlappt = false, angehalten = false, letzteZeile = Date.distantPast
        var fortgesetzt: [UUID: Int] = [:]
        var beiProblemErledigt = false, beiProblemErledigt2 = false
        var abbruchZeit: Date? = nil, zielAngelegt = Set<UUID>(), zielBeantwortet = Set<UUID>(), schrittBefehlErledigt = false
        var schrittSeit: [UUID: (Schritt, Date)] = [:]
        warte({
            for e in m.liste {
                let s = standText(e.stand)
                if vorher[e.id] != s { print("\(zeit()) \(kurz(e)): \(vorher[e.id] ?? "-") -> \(s)  [frei \(Platz.gb(Platz.frei(AppModell.tempBasis))), Schritt \(e.lauf.schritt.map { "\($0)" } ?? "-"), wartet \(e.lauf.wartetAufTeil)]"); vorher[e.id] = s }
            }
            if let h = m.liste.first(where: { $0.stand == .kodieren }), let n = m.liste.first(where: { $0.stand == .einlesen || $0.stand == .abschluss }) {
                if !ueberlappt { print("\(zeit()) UEBERLAPPUNG: \(kurz(n)) \(n.stand) waehrend \(kurz(h)) kodiert") }
                ueberlappt = true
                if schalter.contains("--abbrechen-bei-ueberlappung") {
                    print("\(zeit()) breche ab"); m.abbrechen()
                }
            }
            // --abbrechen-bei-schritt <schritt>: steht ein Film 3 s in diesem Schritt, abbrechen und messen, wie lange es dauert
            for e in m.liste {
                if let s = e.lauf.schritt, schrittSeit[e.id]?.0 != s { schrittSeit[e.id] = (s, Date()) }
                if abbruchZeit == nil, let ai = args.firstIndex(of: "--abbrechen-bei-schritt"), ai + 1 < args.count, let (s, seit) = schrittSeit[e.id],
                   "\(s)" == args[ai + 1], e.stand.laeuft, Date().timeIntervalSince(seit) >= 3 {
                    abbruchZeit = Date(); print("\(zeit()) ABBRECHEN (\(kurz(e)) steht seit 3 s bei \(s))"); m.abbrechen()
                }
                // --bei-schritt-befehl <schritt> "<befehl>": einmal, sobald ein Film diesen Schritt beginnt (z. B. Laufwerk abhaengen)
                if !schrittBefehlErledigt, let bi = args.firstIndex(of: "--bei-schritt-befehl"), bi + 2 < args.count, let s = e.lauf.schritt,
                   "\(s)" == args[bi + 1], e.stand.laeuft {
                    schrittBefehlErledigt = true; print("\(zeit()) bei Schritt \(s) (\(kurz(e))): \(args[bi + 2])"); shell(args[bi + 2])
                }
                // --ziel-anlegen-waehrend-kodieren: die Zieldatei taucht waehrend des Kodierens auf (Frage erst beim Verschieben)
                if schalter.contains("--ziel-anlegen-waehrend-kodieren"), e.stand == .kodieren, !zielAngelegt.contains(e.id), let z = e.zielDatei {
                    zielAngelegt.insert(e.id); FileManager.default.createFile(atPath: z.path, contents: "alte Datei".data(using: .utf8))
                    print("\(zeit()) Zieldatei angelegt: \(z.lastPathComponent)")
                }
                if let a = zielAntwort, let p = e.stand.problem, p.art == .zielVorhanden, !zielBeantwortet.contains(e.id) {
                    zielBeantwortet.insert(e.id)
                    print("\(zeit()) FRAGE \(kurz(e)): \(p.titel) | \(p.warum) | Knoepfe: \(m.aktionen(e).map { "\($0)" }.joined(separator: ",")) -> \(a)")
                    m.ausfuehren(a, e)
                }
            }
            if schalter.contains("--anhalten-bei-2") && !angehalten, m.liste.count > 1, m.liste[1].stand == .kodieren {
                angehalten = true; print("\(zeit()) halte nach diesem Film an"); m.anhalten()
            }
            // Problem: Meldung ausgeben; --fortsetzen / --von-vorn / --quelle-weg reagieren wie ein Benutzer (je Film hoechstens 12x)
            if !beiProblemErledigt, m.liste.contains(where: { $0.stand.istProblem }), let bi = args.firstIndex(of: "--bei-problem"), bi + 1 < args.count {
                beiProblemErledigt = true
                print("\(zeit()) wartende Speicher: \(m.wartendeSpeicher.map { "\($0.name)=\($0.anzahl)" }) | Filme: " + m.liste.map { "\(kurz($0))=\(standText($0.stand))" }.joined(separator: " | "))
                print("\(zeit()) bei Problem: \(args[bi + 1])"); shell(args[bi + 1])
            }
            for e in m.liste {
                guard let p = e.stand.problem, (fortgesetzt[e.id] ?? 0) < 12 else { continue }
                let knoepfe = m.aktionen(e).map { "\($0)" }.joined(separator: ",")
                if let w = wegPfad, e.quelle.path == w {
                    print("\(zeit()) PROBLEM \(kurz(e)): \(p.titel) | \(p.warum) | erhalten: \(p.erhalten) | Knoepfe: \(knoepfe) - Quelle zurueck, Fortsetzen")
                    try? FileManager.default.moveItem(atPath: w + ".weg", toPath: w); wegPfad = nil
                    fortgesetzt[e.id, default: 0] += 1; m.fortsetzen(e)
                } else if schalter.contains("--fortsetzen") && p.fortsetzbar {
                    print("\(zeit()) PROBLEM \(kurz(e)): \(p.titel) | \(p.warum) | erhalten: \(p.erhalten) | Knoepfe: \(knoepfe) -> Fortsetzen")
                    fortgesetzt[e.id, default: 0] += 1; m.fortsetzen(e)
                } else if schalter.contains("--von-vorn") && m.aktionen(e).contains(.vonVorn) {
                    print("\(zeit()) PROBLEM \(kurz(e)): \(p.titel) | \(p.warum) | tun: \(p.tun) | Knoepfe: \(knoepfe) -> Von vorn")
                    // --neuer-zielordner <ordner>: vorher einen anderen Zielordner waehlen
                    if let ni = args.firstIndex(of: "--neuer-zielordner"), ni + 1 < args.count, m.zielOrdner?.path != args[ni + 1] {
                        m.zielOrdner = URL(fileURLWithPath: args[ni + 1], isDirectory: true); print("\(zeit()) neuer Zielordner: \(args[ni + 1])")
                    }
                    fortgesetzt[e.id, default: 0] += 1; m.vonVorn(e)
                } else if schalter.contains("--entfernen-bei-problem") && !beiProblemErledigt2 {
                    beiProblemErledigt2 = true
                    m.entfernenMitFrage(e)
                    print("\(zeit()) Aus der Liste nehmen (\(kurz(e)), Zwischenstand da \(p.erhalten.isEmpty ? "nein" : "ja")): Rueckfrage \(m.entfernenFrageID != nil) | noch in der Liste \(m.liste.contains { $0.id == e.id })")
                }
            }
            // --angehalten-befehl "<befehl>": haelt die Liste an (Laufwerk weg), Befehl ausfuehren, dann alle Filme mit Problem von vorn und weiter
            if case .angehalten(let g) = m.stapel, let ai = args.firstIndex(of: "--angehalten-befehl"), ai + 1 < args.count, !beiProblemErledigt2 {
                beiProblemErledigt2 = true
                print("\(zeit()) angehalten (\(g)): " + m.liste.map { "\(kurz($0))=\(standText($0.stand))" }.joined(separator: " | "))
                m.weiter(); warte({ m.meldung != nil }, 10); print("   Fortsetzen ohne Laufwerk: \(m.meldung ?? "keine Meldung") | \(m.stapel)"); m.meldung = nil
                shell(args[ai + 1])
                for e in m.liste where e.stand.istProblem { print("   Knoepfe \(kurz(e)): \(m.aktionen(e).map { "\($0)" })"); m.vonVorn(e) }
                m.weiter()
            }
            if case .angehalten(let g) = m.stapel, schalter.contains("--anhalten-bei-2") {
                print("\(zeit()) angehalten (\(g)): " + m.liste.map { "\(kurz($0))=\(standText($0.stand))" }.joined(separator: " | "))
                print("   Zwischenordner: \((try? FileManager.default.contentsOfDirectory(atPath: AppModell.tempBasis)) ?? [])")
                func wach() -> String { warte({ false }, 2.5); return sperre().contains("PreventUserIdle") ? "bleibt wach" : "darf schlafen" }
                let a = wach(); m.weiter(); let b = wach()
                print("\(zeit()) weiter | Mac angehalten: \(a), danach: \(b)")
            }
            if Date().timeIntervalSince(letzteZeile) >= 10 {
                letzteZeile = Date()
                print(String(format: "%@ Liste %3.0f%% | rest %.0f s | fertig gegen %@ | Sperre: %@", zeit(), m.listeAnteil * 100, m.listeRest,
                             m.listeFertigUm.formatted(date: .omitted, time: .shortened), sperre().contains("PreventUserIdle") ? "ja" : "nein"))
            }
            // nicht enden, solange ein Problem noch auf die eingestellte Reaktion wartet (sperre() laesst die Ereignisschleife laufen -
            // das Problem kann innerhalb dieses Durchgangs entstehen, nach der Reaktion darauf)
            let reaktionOffen = m.liste.contains { e in
                guard e.stand.istProblem, (fortgesetzt[e.id] ?? 0) == 0 else { return false }
                return (schalter.contains("--von-vorn") && m.aktionen(e).contains(.vonVorn)) || (schalter.contains("--entfernen-bei-problem") && !beiProblemErledigt2)
            }
            return m.zustand != .kodiere && !reaktionOffen && !(schalter.contains("--fortsetzen") && m.liste.contains { ($0.stand.problem?.fortsetzbar ?? false) && (fortgesetzt[$0.id] ?? 0) < 3 })
        }, 7200)
        // nach einer Antwort auf "Zieldatei gibt es schon" laeuft das Verschieben im Hintergrund weiter -> bis zum Ende abwarten
        if zielAntwort != nil { warte({ !m.liste.contains { $0.stand.problem?.art == .zielVorhanden || $0.stand.laeuft } }, 120) }
        print("\(zeit()) Ende: zustand \(m.zustand), stapel \(m.stapel), Ueberlappung \(ueberlappt)")
        // --lsof-am-ende: offene Protokolldateien dieses Prozesses (keine offene Datei je Film)
        if schalter.contains("--lsof-am-ende") { print("   offene .log-Dateien: \(shellAusgabe("lsof -p \(getpid()) 2>/dev/null | grep -c '\\.log$' || true").trimmingCharacters(in: .whitespacesAndNewlines))") }
        // --nach-ende-fortsetzen <datei>: nach dem Ende einen Film hinzufuegen, dann einen Film mit Problem fortsetzen - nur dieser
        // darf laufen, der neue bleibt "bereit"
        if let fi = args.firstIndex(of: "--nach-ende-fortsetzen"), fi + 1 < args.count {
            m.hinzufuegen([URL(fileURLWithPath: args[fi + 1])]); warte({ m.liste.contains { $0.name == URL(fileURLWithPath: args[fi + 1]).lastPathComponent && $0.stand == .bereit } }, 300)
            if let e = m.liste.first(where: { $0.stand.problem?.fortsetzbar == true }) {
                print("\(zeit()) C4: fortsetzen \(kurz(e)) bei Zustand \(m.zustand); Liste: " + m.liste.map { "\(kurz($0))=\(standText($0.stand))" }.joined(separator: " | "))
                m.fortsetzen(e)
                warte({ m.zustand == .kodiere }, 30); warte({ m.zustand != .kodiere }, 900)
                print("\(zeit()) C4: danach Zustand \(m.zustand); Liste: " + m.liste.map { "\(kurz($0))=\(standText($0.stand))" }.joined(separator: " | "))
            } else { print("C4: kein fortsetzbarer Film") }
        }
        if let a = abbruchZeit { print(String(format: "   ABBRUCH-DAUER: %.1f s vom Abbrechen bis zum Ende", Date().timeIntervalSince(a))) }
        for e in m.liste { if let p = e.stand.problem { print("   MELDUNG \(kurz(e)):\n     titel: \(p.titel)\n     warum: \(p.warum)\n     erhalten: \(p.erhalten)\n     tun: \(p.tun)\n     knoepfe: \(m.aktionen(e).map { "\($0)" }.joined(separator: ", "))\n     technik: \(p.technik.replacingOccurrences(of: "\n", with: " / ").prefix(300))") } }
        for e in m.liste where e.stand == .fertig {
            print("   SCHRITTE \(kurz(e)): " + e.lauf.schritte.map { "\($0.0)=\(e.lauf.schrittDauer[$0.0].map { String(format: "%.0fs", $0) } ?? "-")" }.joined(separator: " ")
                  + String(format: " | vergangen %.0f s, Wartezeit %.0f s, Dauer %.0f s, fertig-Haken %@", e.lauf.vergangen, e.lauf.wartezeit, e.ergebnisSekunden, e.lauf.fertig ? "ja" : "nein"))
        }
        for e in m.liste { print("   \(kurz(e)): \(standText(e.stand)) \(e.ergebnisZiel?.lastPathComponent ?? "") \(e.ergebnisBytes) Bytes") }
        print("   Zwischenordner danach: \((try? FileManager.default.contentsOfDirectory(atPath: AppModell.tempBasis)) ?? [])")
        print("   Sperre danach: \(sperre().contains("PreventUserIdle") ? "ja" : "nein")")
        print("   Listendatei da: \(FileManager.default.fileExists(atPath: Ablage.daten.appendingPathComponent("liste-vtvorschau.json").path))")
        speichern("stapel-ende", m)
        for k in ["zwischenordner", "quelleInPapierkorb", "sprachen", "sonstStandard", "zusatz", "fruehereZusaetze"] { UserDefaults.standard.removeObject(forKey: k) }
        exit(0)
    }
}

// --kopiertest <von> <nach>: grosse Datei kopieren wie Schritt 6 (Speicher/Fehlerpfad pruefen)
if args.count > 3 && args[1] == "--kopiertest" {
    do { try Kodierer.kopiereDatei(args[2], args[3]) { _ in }; print("kopiert") } catch { print("Fehler: \(error)") }
    exit(0)
}

// --installtest: Startpruefung + "Jetzt installieren" ohne Fenster (mit VT_TEST_FEHLT / VT_TEST_KEIN_BREW / VT_TEST_NUR_PKG_PRUEFEN)
if args.count > 1 && args[1] == "--installtest" {
    MainActor.assumeIsolated {
        let m = AppModell(vtenc: "/dev/null")
        m.pruefen()
        print("Zustand: \(m.zustand), fehlt: \(m.einrichtung.werkzeuge.filter { !$0.vorhanden }.map { $0.name }), brewFehlt: \(m.einrichtung.brewFehlt)")
        if m.zustand == .fehlt {
            m.installieren()
            let t0 = Date()
            while m.zustand == .installiere && Date().timeIntervalSince(t0) < 900 { RunLoop.main.run(until: Date().addingTimeInterval(0.3)) }
            for z in m.einrichtung.zeilen.suffix(12) { print("  | \(z)") }
            print("Zustand danach: \(m.zustand)")
            if let f = m.einrichtung.fehler { print("Fehler: \(f)\nDetails:\n\(m.einrichtung.details ?? "-")") }
        }
    }
    exit(0)
}

if args.count > 1, args[1].hasPrefix("-"), args[1] != "--tastentest" { print("unbekannter Schalter \(args[1])"); exit(2) }
if args.count < 2 || !args[1].hasPrefix("-") { try? FileManager.default.createDirectory(atPath: Bildausgabe.ordner, withIntermediateDirectories: true) }

func beispielBild(_ w: Int, _ h: Int, _ balken: Raender) -> NSImage {
    let img = NSImage(size: NSSize(width: w, height: h))
    img.lockFocus()
    NSColor.black.setFill(); NSRect(x: 0, y: 0, width: w, height: h).fill()
    let (ob, un, li, re) = (balken.oben, balken.unten, balken.links, balken.rechts)
    let r = NSRect(x: li, y: un, width: w - li - re, height: h - ob - un)
    NSGradient(colors: [NSColor(red: 0.11, green: 0.24, blue: 0.43, alpha: 1), NSColor(red: 0.91, green: 0.55, blue: 0.29, alpha: 1)])!
        .draw(in: r, angle: -90)
    NSColor(red: 0.3, green: 0.2, blue: 0.31, alpha: 1).setFill()
    NSBezierPath(ovalIn: NSRect(x: r.minX - r.width * 0.1, y: r.minY - r.height * 0.5, width: r.width * 1.2, height: r.height * 0.8)).fill()
    img.unlockFocus()
    return img
}

/// Ansicht in einem unsichtbaren Fenster aufbauen und von der AppKit-Ansicht ein Bild machen (zeichnet echte Bedienelemente)
/// Wohin die Bilder kommen (bei den Laeufen mit Schalter: in den laufenden Ordner). Auswahl (spart Rechenzeit):
/// VT_VORSCHAU_NUR=<praefix>,<praefix>,...  rendert nur Ansichten, deren Name so beginnt (z. B. "10-,11-,12-").
/// Eigener Typ, weil die Laeufe Bilder schreiben, bevor der Hauptteil weiter unten an der Reihe ist.
enum Bildausgabe {
    static let ordner: String = { let a = CommandLine.arguments; return a.count < 2 ? "vorschau" : a[1].hasPrefix("-") ? "." : a[1] }()
    static let nur: [String]? = ProcessInfo.processInfo.environment["VT_VORSCHAU_NUR"].flatMap { $0.isEmpty ? nil : $0.split(separator: ",").map(String.init) }
}

@MainActor func fensterBild<V: View>(_ inhalt: V, _ name: String, dunkel: Bool) {
    if let nur = Bildausgabe.nur, !nur.contains(where: { name.hasPrefix($0) }) { return }
    _ = NSApplication.shared
    // Leserichtung wie in der App (AppKit spiegelt dort bei Arabisch/Hebraeisch; ein Kommandozeilen-Programm bekommt das nicht)
    let sprache = Locale.Language(identifier: Bundle.main.preferredLocalizations.first ?? "de")
    let host = NSHostingView(rootView: inhalt.background(Color(nsColor: .windowBackgroundColor))
        .environment(\.layoutDirection, sprache.characterDirection == .rightToLeft ? .rightToLeft : .leftToRight))
    host.appearance = NSAppearance(named: dunkel ? .darkAqua : .aqua)
    let groesse = host.fittingSize
    let w = NSWindow(contentRect: NSRect(origin: .zero, size: groesse), styleMask: [.borderless], backing: .buffered, defer: false)
    w.appearance = host.appearance
    w.contentView = host
    w.setFrameOrigin(NSPoint(x: -10000, y: -10000))
    w.orderFront(nil)
    host.layoutSubtreeIfNeeded()
    // ar/he: in der echten App ist AppKit selbst rechts-nach-links (alle NSViews erben das von NSApp, Segmentleiste
    // gespiegelt - 08.12. mit Test-App-Paket gemessen). Ein Kommandozeilen-Programm bekommt das nicht -> an die
    // AppKit-Bedienelemente weitergeben, damit das Bild der App entspricht.
    if sprache.characterDirection == .rightToLeft {
        func rtl(_ v: NSView) { v.userInterfaceLayoutDirection = .rightToLeft; v.subviews.forEach(rtl) }
        RunLoop.main.run(until: Date().addingTimeInterval(0.3)); rtl(host); host.needsLayout = true; host.layoutSubtreeIfNeeded()
    }
    RunLoop.main.run(until: Date().addingTimeInterval(0.8))
    guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { print("FEHLER \(name)"); return }
    host.cacheDisplay(in: host.bounds, to: rep)
    w.orderOut(nil)
    if let png = rep.representation(using: .png, properties: [:]) {
        try? png.write(to: URL(fileURLWithPath: "\(Bildausgabe.ordner)/\(name).png"))
        print("\(name).png \(Int(groesse.width))x\(Int(groesse.height)) (AppKit)")
    }
}

/// Alle Zustaende ueber die echte AppKit-Ansicht abbilden (zeichnet Segmente, Fortschrittsbalken, scrollende Liste -
/// ImageRenderer zeigte dort nur Platzhalter). `gross` wirkt unter macOS ohnehin nicht.
@MainActor func speichern(_ name: String, _ m: AppModell, dunkel: Bool = false, gross: Bool = false) {
    fensterBild(Hauptinhalt(modell: m), name, dunkel: dunkel)
}


// Beispieldaten in der Sprache des Renders: dieselben Texte/Funktionen wie die App (Spurnamen, Dauer, Schritte, Meldungen)
func spur(_ id: Int, _ sprache: String, _ codec: String, _ kanaele: Int, name: String = "") -> Spur {
    Spur(id: id, typ: "audio", codec: codec, codecID: "", sprache: sprache, spracheIETF: "", kanaele: kanaele, standard: id == 1,
         erzwungen: false, name: name, profil: "", bitrate: 0, bilder: 0)
}
let tonBeispiel = punktZeile([spur(1, "ger", "TrueHD Atmos", 8), spur(2, "ger", "DTS-HD Master Audio", 6)].map(tonName))
let utBeispiel = String(localized: "\(sprachName("ger")) erzwungen (\(String(localized: "untertitel.text", defaultValue: "Text")))")
let ohneTonspur = String(localized: "Keine Tonspur in deinen Sprachen gefunden:\n\("• " + spurAnzeige(spur(1, "rus", "DTS-HD Master Audio", 2, name: "Stereo")))")

func beispielInfo(_ name: String, _ res: String, _ fmt: [(String, Bool)], _ minuten: Double, balken: Raender = Raender(oben: 280, unten: 280),
                  w: Int = 3840, h: Int = 2160, dv: Bool = true, rausch: Double? = 2.18, k1080: Bool = false) -> FilmInfo {
    FilmInfo(dateiName: name, aufloesung: res, formate: fmt, dauer: dauerText(minuten * 60), tonText: tonBeispiel,
             untertitelText: utBeispiel, balken: balken, quellW: w, quellH: h, dvAnzeigen: dv, dvMoeglich: dv,
             hdr10plus: true, rauschIndex: rausch, klasse1080: k1080)
}

@MainActor func eintrag(_ name: String, _ stand: EintragStand, info: FilmInfo? = nil, staerke: Double = 0.73) -> Eintrag {
    let e = Eintrag(quelle: URL(fileURLWithPath: "/Volumes/Serien/Beispielserie/\(name)"))
    e.stand = stand; e.info = info; e.staerke = staerke; e.schaetzBilder = 63000; e.klasse = .hd
    e.zielDatei = URL(fileURLWithPath: "/Volumes/Serien fertig/" + name.replacingOccurrences(of: ".mkv", with: "_vt.mkv"))
    return e
}

// --tastentest: Filmliste ohne Maus bedienen (Pfeiltasten, Leertaste, VoiceOver) - echte Ereignisse an ein unsichtbares Fenster
if args.count > 1 && args[1] == "--tastentest" {
    final class Tastenfenster: NSWindow { override var canBecomeKey: Bool { true } }
    MainActor.assumeIsolated {
        guard Testschalter.wert("DATEN") != nil else { print("nur mit VT_TEST_DATEN"); exit(1) }
        _ = NSApplication.shared
        var schlecht = 0
        @MainActor func p(_ was: String, _ gut: Bool) { print(gut ? "ok    \(was)" : "FEHLT \(was)"); if !gut { schlecht += 1 } }
        @MainActor func fenster(_ m: AppModell) -> NSWindow {
            let host = NSHostingView(rootView: Hauptinhalt(modell: m)), g = host.fittingSize
            let w = Tastenfenster(contentRect: NSRect(origin: .zero, size: g), styleMask: [.borderless], backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false; w.contentView = host; w.setFrameOrigin(NSPoint(x: -10000, y: -10000)); w.makeKeyAndOrderFront(nil); warteKurz(0.6)
            return w
        }
        @MainActor func taste(_ w: NSWindow, _ code: UInt16, _ z: String) {
            for art in [NSEvent.EventType.keyDown, .keyUp] {
                if let e = NSEvent.keyEvent(with: art, location: .zero, modifierFlags: code == 49 ? [] : [.numericPad, .function], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                            context: nil, characters: z, charactersIgnoringModifiers: z, isARepeat: false, keyCode: code) { w.sendEvent(e) }
            }
            warteKurz(0.25)
        }
        @MainActor func ab(_ w: NSWindow) { taste(w, 125, "\u{F701}") }
        @MainActor func auf(_ w: NSWindow) { taste(w, 126, "\u{F700}") }
        // Bedienhilfen: SwiftUI baut sie erst auf, wenn ein Hilfsprogramm da ist (hier vorgegeben); seine Elemente tragen das Protokoll nicht im Typ,
        // antworten aber auf dieselben Namen -> ueber Schluessel abfragen
        NSApplication.shared.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: true as NSNumber, with: "AXEnhancedUserInterface" as NSString)
        @MainActor func elemente(_ o: NSObject, _ tiefe: Int = 0) -> [NSObject] {
            tiefe > 40 ? [] : [o] + ((o.value(forKey: "accessibilityChildren") as? [NSObject]) ?? []).flatMap { elemente($0, tiefe + 1) }
        }
        @MainActor func zeile(_ w: NSWindow, _ name: String) -> NSObject? {
            elemente(w.contentView!).first { $0.value(forKey: "accessibilityRole") as? String == "AXButton" && $0.value(forKey: "accessibilityLabel") as? String == name }
        }
        @MainActor func druecken(_ w: NSWindow, _ name: String) { _ = zeile(w, name)?.perform(NSSelectorFromString("accessibilityPerformPress")); warteKurz(0.3) }
        @MainActor func istMarkiert(_ w: NSWindow, _ name: String) -> Bool { zeile(w, name)?.value(forKey: "isAccessibilitySelected") as? Bool ?? false }
        let namen = ["A.mkv", "B.mkv", "C.mkv"]
        @MainActor func modell(_ stand: [EintragStand]) -> AppModell {
            let m = AppModell(vtenc: "/dev/null")
            m.liste = zip(namen, stand).map { eintrag($0, $1, info: beispielInfo($0, "4K", [], 100)) }
            return m
        }
        // Auswahl
        let m = modell([.bereit, .bereit, .bereit]); m.zustand = .auswahl; m.auswahlID = m.liste[0].id
        let w = fenster(m)
        @MainActor func gewaehlt() -> String { m.gewaehlt?.name ?? "-" }
        p("VoiceOver findet jede Zeile als Schalter", namen.allSatisfy { zeile(w, $0) != nil })
        p("VoiceOver: Zeile nennt den Stand", !((zeile(w, "B.mkv")?.value(forKey: "accessibilityValue") as? String) ?? "").isEmpty)
        druecken(w, "B.mkv")
        p("VoiceOver: druecken waehlt den Film", gewaehlt() == "B.mkv")
        p("VoiceOver: gewaehlte Zeile gekennzeichnet", istMarkiert(w, "B.mkv") && !istMarkiert(w, "A.mkv"))
        ab(w); p("Pfeil ab", gewaehlt() == "C.mkv")
        ab(w); p("Pfeil ab am Ende bleibt stehen", gewaehlt() == "C.mkv")
        auf(w); auf(w); p("Pfeil auf", gewaehlt() == "A.mkv")
        let aktionen = zeile(w, "B.mkv")?.value(forKey: "accessibilityCustomActions") as? [NSAccessibilityCustomAction] ?? []
        p("VoiceOver: Aktionen Entfernen und Nach oben", aktionen.count == 2)
        if let a = aktionen.first(where: { $0.name == String(localized: "Nach oben") }) { if let h = a.handler { _ = h() } else if let s = a.selector { _ = a.target?.perform(s, with: a) } }
        warteKurz(0.3)
        p("VoiceOver: nach oben", m.liste.map(\.name) == ["B.mkv", "A.mkv", "C.mkv"])
        w.close()
        // Status: Leertaste auf einem Film mit Problem oeffnet dessen Meldung
        let m2 = modell([.fertig, .kodieren, .problem(Problem(art: .programm, titel: "Test"))]); m2.zustand = .kodiere
        let w2 = fenster(m2)
        druecken(w2, "A.mkv")
        ab(w2); ab(w2); p("Status: Pfeiltaste allein oeffnet nichts", m2.problemBlattID == nil)
        taste(w2, 49, " "); p("Status: Leertaste oeffnet das Problem", m2.problemBlattID == m2.liste[2].id)
        // Aus der Liste nehmen (1.8.3): in jedem Stand im Rechtsklick-Menue und mit Cmd-Backspace fuer die markierte Zeile
        m2.problemBlattID = nil; warteKurz(0.5)
        w2.close()
        let m3 = modell([.kodieren, .bereit, .problem(Problem(art: .programm, titel: "Test", fortsetzbar: true))]); m3.zustand = .kodiere; m3.stapel = .laeuft
        let w3 = fenster(m3)
        @MainActor func menue(_ name: String) -> [NSMenuItem] {
            guard let z = zeile(w3, name), let r = (z.value(forKey: "accessibilityFrame") as? NSValue)?.rectValue else { return [] }
            let ort = w3.convertPoint(fromScreen: NSPoint(x: r.midX, y: r.midY))
            guard let ev = NSEvent.mouseEvent(with: .rightMouseDown, location: ort, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w3.windowNumber,
                                              context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { return [] }
            var v = w3.contentView!.hitTest(w3.contentView!.convert(ort, from: nil))
            while let x = v { if let me = x.menu(for: ev) { me.update(); return me.items.filter { !$0.isSeparatorItem } }; v = x.superview }
            return []
        }
        let weg = String(localized: "Aus der Liste nehmen"), weiter = String(localized: "Fortsetzen"), neu = String(localized: "Von vorn beginnen")
        p("Rechtsklick: laufender Film laesst sich herausnehmen", menue("A.mkv").first?.title == weg)
        p("Rechtsklick: wartender Film laesst sich herausnehmen", menue("B.mkv").first?.title == weg)
        p("Rechtsklick: Film mit Problem auch fortsetzen", menue("C.mkv").prefix(2).map(\.title) == [weg, weiter])
        p("Rechtsklick: Fortsetzen und Von vorn nur bei Problem", !menue("A.mkv").contains { [weiter, neu].contains($0.title) })
        p("Cmd-Backspace: ohne Markierung nichts", m3.zuEntfernen == nil)
        druecken(w3, "A.mkv"); p("Cmd-Backspace: angeklickter Film", m3.zuEntfernen?.name == "A.mkv")
        druecken(w3, "A.mkv"); p("Cmd-Backspace: wieder abgewaehlt nichts", m3.zuEntfernen == nil)
        ab(w3); p("Cmd-Backspace: Film der Pfeiltasten", m3.zuEntfernen?.name == "B.mkv")
        m3.filter = .laeuft; warteKurz(0.4); p("Cmd-Backspace: ausgeblendeter Film nie", m3.zuEntfernen == nil); m3.filter = nil; warteKurz(0.4)
        m3.entfernenMitFrage(m3.liste[1]); p("wartender Film: ohne Frage weg", m3.liste.map(\.name) == ["A.mkv", "C.mkv"] && m3.entfernenFrageID == nil)
        m3.entfernenMitFrage(m3.liste[0]); p("laufender Film: erst fragen", m3.entfernenFrageEintrag?.name == "A.mkv" && m3.liste.count == 2)
        print(schlecht == 0 ? "alles in Ordnung" : "\(schlecht) fehlen"); exit(schlecht == 0 ? 0 : 1)
    }
}

MainActor.assumeIsolated {
    UserDefaults.standard.removeObject(forKey: "standardOrdner")
    let m = AppModell(vtenc: "/dev/null")

    m.zustand = .fehlt
    m.einrichtung.werkzeuge = [WerkzeugStatus(name: "ffmpeg", formel: "ffmpeg", vorhanden: true), WerkzeugStatus(name: "ffprobe", formel: "ffmpeg", vorhanden: true),
                   WerkzeugStatus(name: "mkvmerge", formel: "mkvtoolnix", vorhanden: true), WerkzeugStatus(name: "dovi_tool", formel: "dovi_tool", vorhanden: false),
                   WerkzeugStatus(name: "hdr10plus_tool", formel: "hdr10plus_tool", vorhanden: false)]
    speichern("1-werkzeuge", m)

    m.zustand = .bereit
    speichern("2-leer", m)

    // --- ein Film: Ansichten wie in 1.0
    let e1 = Eintrag(quelle: URL(fileURLWithPath: "/Volumes/Filme/Beispielfilm (2010) 2160p.mkv"))
    e1.stand = .bereit
    e1.info = beispielInfo("Beispielfilm (2010) 2160p.mkv", "4K · 3840×2160", [("HDR10+", true), ("HDR10", true), (String(localized: "\(10) bit"), false)], 148)
    e1.vorschau = beispielBild(1280, 720, Raender(oben: 93, unten: 93))
    e1.staerke = 0.73
    m.liste = [e1]
    m.zustand = .auswahl
    speichern("3-auswahl-4k-hdr10plus", m)
    speichern("3b-auswahl-dunkel", m, dunkel: true)

    let e2 = Eintrag(quelle: URL(fileURLWithPath: "/Volumes/Filme/Beispiel (1985) 1080p.mkv"))
    e2.stand = .bereit
    e2.info = FilmInfo(dateiName: "Beispiel (1985) 1080p.mkv", aufloesung: "Full HD · 1920×1080", formate: [("SDR", false), (String(localized: "\(8) bit"), false)],
                       dauer: dauerText(142 * 60), tonText: tonName(spur(1, "ger", "DTS-HD Master Audio", 6)), untertitelText: String(localized: "untertitel.keine", defaultValue: "keine"),
                       balken: Raender(links: 200, rechts: 240),   // ungleich: prueft, dass links/rechts im Filmbild nie gespiegelt werden
                       quellW: 1920, quellH: 1080, dvAnzeigen: false, dvMoeglich: false, hdr10plus: false, rauschIndex: 9.79, klasse1080: true)
    e2.vorschau = beispielBild(1280, 720, Raender(links: 133, rechts: 160))
    e2.staerke = 1.0
    m.liste = [e2]
    speichern("4-auswahl-fullhd-seitlich", m)
    e2.info?.formate = [("Dolby Vision", true), ("HDR10+", true), ("HDR10", true), (String(localized: "\(10) bit"), false)]
    e2.info?.aufloesung = "4K · 3840×2160"; e2.info?.dauer = dauerText(148 * 60)
    speichern("4b-auswahl-viele-infokaesten", m)
    speichern("4c-auswahl-grosse-schrift", m, gross: true)

    var l = Laufstatus()
    l.schritte = [(.einlesen, String(localized: "Film von „\("Filme")“ einlesen")), (.sichern, String(localized: "HDR10+-Daten sichern")),
                  (.kodieren, String(localized: "Entrauschen, kodieren und Helligkeit messen")), (.dvErzeugen, String(localized: "Dolby Vision aus HDR10+ erzeugen")),
                  (.einsetzen, String(localized: "Dolby Vision und HDR10+ einsetzen")), (.zusammensetzen, String(localized: "Ton, Untertitel und Kapitel einfügen")),
                  (.pruefen, String(localized: "Ergebnis prüfen")), (.verschieben, String(localized: "In den Zielordner verschieben"))]
    l.schritt = .kodieren; l.schrittAnteil = 0.43; l.bilder = 91600; l.gesamt = 213100; l.fps = 46
    l.start = Date().addingTimeInterval(-40 * 60); l.jetzt = Date()
    l.schrittDauer = [.einlesen: 360, .sichern: 50]
    l.staerkeText = punktZeile([stufeName(.auto), komma(0.73)]); l.bildText = "3840×1600"; l.dvText = String(localized: "aus HDR10+ erzeugt"); l.zielText = "Filme fertig"
    l.abschnitte = 2
    l.restSekunden = 2920
    e1.lauf = l; e1.stand = .kodieren
    m.liste = [e1]
    m.zustand = .kodiere
    UserDefaults.standard.set(true, forKey: "detailsOffen")
    Geraet.laptopErzwingen = true
    speichern("5-status-details-macbook", m)
    speichern("5c-status-macbook-grosse-schrift", m, gross: true)
    Geraet.laptopErzwingen = false
    speichern("5b-status-details-mac", m)
    Geraet.laptopErzwingen = true
    UserDefaults.standard.set(false, forKey: "detailsOffen")
    speichern("6-status-kompakt", m)
    var l2 = l
    l2.schritte = [(.einlesen, String(localized: "Film von „\("Filme")“ einlesen")), (.kodieren, String(localized: "Entrauschen und kodieren")),
                   (.zusammensetzen, String(localized: "Ton und Kapitel einfügen")), (.pruefen, String(localized: "Ergebnis prüfen")),
                   (.verschieben, String(localized: "In den Zielordner verschieben"))]
    l2.schritt = .verschieben; l2.schrittAnteil = 0.62; l2.schrittDauer = [.einlesen: 120, .kodieren: 1260, .zusammensetzen: 40, .pruefen: 25]
    l2.restSekunden = 55
    e1.lauf = l2; e1.stand = .abschluss
    speichern("6b-status-fullhd-sdr-kopieren", m)
    var l3 = l   // erster Film auf einem neuen Mac: einmalige Tempo-Messung (nach dem Sichern, direkt vor dem Kodieren)
    l3.schritte.insert((.tempo, String(localized: "Tempo dieses Macs einmalig messen")), at: 2)
    l3.schritt = .tempo; l3.schrittAnteil = 0.5; l3.bilder = 0; l3.gesamt = 0; l3.fps = 0; l3.abschnitte = 0
    l3.schrittDauer = [.einlesen: 360, .sichern: 50]; l3.tempoSekunden = 90; l3.start = Date().addingTimeInterval(-7 * 60)
    l3.restSekunden = 5690
    e1.lauf = l3; e1.stand = .kodieren
    UserDefaults.standard.set(true, forKey: "detailsOffen")
    speichern("5d-status-tempo-messung", m)

    e1.stand = .fertig
    e1.ergebnisZiel = URL(fileURLWithPath: "/Volumes/Filme fertig/Beispielfilm (2010) 2160p_vt.mkv")
    e1.ergebnisBytes = 18_400_000_000; e1.ergebnisSekunden = 5460
    m.zustand = .fertig
    speichern("7-fertig", m)

    m.fehlerText = ohneTonspur
    m.fehlerProtokoll = "/tmp/x.log"
    m.zustand = .fehler
    speichern("8-fehler", m)
    m.fehlerProtokoll = nil

    // --- Liste (Serien, 30 Eintraege)
    let fhd = { (n: Int) in beispielInfo("Beispielserie.S01E\(n).mkv", "Full HD · 1920×1080", [("SDR", false), (String(localized: "\(8) bit"), false)], 44,
                                          balken: Raender(), w: 1920, h: 1080, dv: false, rausch: 3.1, k1080: true) }
    var es: [Eintrag] = []
    for n in 1...5 { es.append(eintrag(String(format: "Beispielserie.S01E%02d.German.DL.1080p.BluRay.x264.mkv", n), .bereit, info: fhd(n), staerke: 0.55 + 0.04 * Double(n))) }
    es[0].vorschau = beispielBild(1280, 720, Raender())
    es[3].stand = .analyse; es[3].info = nil; es[3].analyseText = String(localized: "Rauschen: Stelle \(12) von \(20)"); es[3].analyseAnteil = 0.61
    es[4].stand = .problem(.init(art: .quelleUngeeignet, titel: String(ohneTonspur.split(separator: "\n").first!.dropLast()), warum: ohneTonspur, tun: String(localized: "Diese Quelle kann RefineOwl nicht verarbeiten."))); es[4].info = nil
    m.liste = es; m.auswahlID = es[0].id
    m.stufe = .aus
    for e in es { e.staerke = 0 }
    es[2].zielHinweis = String(localized: "\("Beispielserie.S01E03.German.DL.1080p.BluRay.x264_vt.mkv") gibt es dort schon")
    m.zustand = .auswahl
    speichern("4d-auswahl-liste", m)
    m.auswahlID = es[3].id
    speichern("4e-auswahl-liste-analyse", m)
    // 1.3.1: Zieldatei gibt es schon -> Frage Ersetzen / Beide behalten / Abbrechen
    es[2].zielDatei = URL(fileURLWithPath: "/Volumes/NAS/Serien/Beispielserie.S01E03.German.DL.1080p.BluRay.x264_vt.mkv", isDirectory: false)
    m.auswahlID = es[2].id
    fensterBild(ZielFrage(e: es[2], m: m, name: "Beispielserie.S01E03.German.DL.1080p.BluRay.x264_vt.mkv").padding(16).frame(width: 340),
                "4f-zielfrage", dunkel: false)
    m.stufe = .auto

    var viele: [Eintrag] = []
    for n in 1...30 {
        let s = n <= 15 ? 1 : 2, ep = n <= 15 ? n : n - 15
        let e = eintrag(String(format: "Beispielserie.S%02dE%02d.German.DL.1080p.BluRay.x264.mkv", s, ep), .bereit, info: fhd(n), staerke: 0.55)
        viele.append(e)
    }
    for i in 0..<12 { viele[i].stand = .fertig; viele[i].ergebnisBytes = 1_150_000_000 + Int64(i) * 31_000_000; viele[i].ergebnisSekunden = 372 + Double(i * 7) }
    var lk = Laufstatus()
    lk.schritte = [(.einlesen, String(localized: "Film von „\("Filme")“ einlesen")), (.kodieren, String(localized: "Entrauschen und kodieren")),
                   (.zusammensetzen, String(localized: "Ton, Untertitel und Kapitel einfügen")), (.pruefen, String(localized: "Ergebnis prüfen")),
                   (.verschieben, String(localized: "In den Zielordner verschieben"))]
    lk.schritt = .kodieren; lk.schrittAnteil = 0.43; lk.bilder = 27100; lk.gesamt = 63000; lk.fps = 141
    lk.start = Date().addingTimeInterval(-4 * 60); lk.jetzt = Date(); lk.schrittDauer = [.einlesen: 31]
    lk.staerkeText = punktZeile([stufeName(.auto), komma(0.55)]); lk.bildText = "1920×1080"; lk.dvText = String(localized: "keins"); lk.zielText = "Serien fertig"; lk.abschnitte = 2; lk.restSekunden = 280
    viele[12].stand = .kodieren; viele[12].lauf = lk
    var le = Laufstatus()
    le.schritte = lk.schritte; le.schritt = .einlesen; le.schrittAnteil = 0.7; le.start = Date().addingTimeInterval(-20); le.restSekunden = 60
    viele[13].stand = .einlesen; viele[13].lauf = le
    viele[22].stand = es[4].stand
    m.liste = viele
    m.stapelStart = Date().addingTimeInterval(-80 * 60); m.jetzt = Date()
    m.listeAnteil = 0.42   // in der App im Takt berechnet
    m.stapel = .laeuft
    m.zustand = .kodiere
    UserDefaults.standard.set(false, forKey: "detailsOffenListe")
    speichern("5e-status-liste", m)
    Geraet.laptopErzwingen = false
    UserDefaults.standard.set(true, forKey: "detailsOffenListe")
    speichern("5f-status-liste-details-mac", m)
    UserDefaults.standard.set(false, forKey: "detailsOffenListe")
    Geraet.laptopErzwingen = true
    m.filter = .probleme
    speichern("5g-status-liste-filter-probleme", m)
    m.filter = nil
    viele[13].stand = .bereit; viele[13].lauf = Laufstatus()
    m.stapel = .angehalten(String(localized: "nach diesem Film angehalten"))   // einziger Grund seit 1.3.0
    speichern("5h-status-liste-angehalten", m)
    m.stapel = .haeltAn
    speichern("5i-status-liste-haelt-an", m)

    for i in 12..<30 where i != 22 { viele[i].stand = .fertig; viele[i].ergebnisBytes = 1_200_000_000; viele[i].ergebnisSekunden = 380 }
    m.stapel = .ruht
    m.stapelStart = Date().addingTimeInterval(-(3 * 3600 + 25 * 60)); m.jetzt = Date()
    m.zustand = .fertig
    speichern("7b-fertig-liste", m)

    // --- 1.3.0: Problem-Meldungen, Speicher-Hinweis, Entfernen, Zielwarnung, fertige Schrittliste
    let film = Eintrag(quelle: URL(fileURLWithPath: "/Users/beispiel/nas/Filme/Beispielfilm (2010) 2160p.mkv", isDirectory: false))
    film.info = e1.info; film.vorschau = e1.vorschau; film.protokollPfad = "/tmp/x.log"
    let pHaengt = Problem(art: .haengt, schritt: .verschieben, titel: String(localized: "Zielordner antwortet nicht"),
                          warum: String(localized: "„\("Filme")“ hat beim Schritt „\(schrittName(.verschieben))“ nicht mehr geantwortet."),
                          erhalten: String(localized: "Der fertige Film, alle Prüfungen bestanden. Er liegt im Ordner „RefineOwl“ in deinem Filme-Ordner."),
                          tun: String(localized: "Sobald „\("Filme")“ wieder antwortet: Fortsetzen."),
                          technik: "Schritt: Verschieben\nVerschieben ans Ziel fehlgeschlagen: Zielordner nicht erreichbar - die fertige Datei liegt in /Users/beispiel/Movies/RefineOwl/Beispielfilm (2010) 2160p_vt.mkv",
                          lokal: "/Users/beispiel/Movies/RefineOwl/Beispielfilm (2010) 2160p_vt.mkv", speicher: "Filme",
                          speicherKennung: "smb://server/filme", fortsetzbar: true)
    let pProgramm = Problem(art: .programm, schritt: .einsetzen, titel: String(localized: "\("dovi_tool") ist beim Schritt „\(schrittName(.einsetzen))“ abgebrochen"),
                            warum: String(localized: "Das Programm \("dovi_tool") hat mit einem Fehler aufgehört. Seine letzten Meldungen stehen unter „Technische Details“."),
                            erhalten: String(localized: "Das kodierte Video ist noch da. Fortsetzen macht beim Schritt „\(schrittName(.einsetzen))“ weiter."),
                            tun: String(localized: "Fortsetzen versucht den Schritt noch einmal."),
                            technik: "Schritt: Einsetzen\ndovi_tool fehlgeschlagen (Fehlercode 101)\nError: Invalid RPU at frame 12345", fortsetzbar: true)
    film.stand = .problem(pHaengt)
    m.liste = [film]; m.auswahlID = film.id
    fensterBild(ProblemBlatt(e: film, m: m), "10-problem-blatt-verschieben", dunkel: false)
    fensterBild(ProblemBlatt(e: film, m: m), "10b-problem-blatt-dunkel", dunkel: true)
    // 1.3.1: fertiger Film, Zieldatei gibt es schon
    film.stand = .problem(Problem(art: .zielVorhanden, schritt: .verschieben, titel: String(localized: "Zieldatei gibt es schon"),
                                  warum: zielFrage("Beispielfilm (2010) 2160p_vt.mkv"),
                                  erhalten: String(localized: "Der fertige Film, alle Prüfungen bestanden. Er liegt im Ordner „RefineOwl“ in deinem Filme-Ordner."),
                                  technik: "Schritt: Verschieben\nZiel existiert schon: /Users/beispiel/nas/Filme/Beispielfilm (2010) 2160p_vt.mkv",
                                  lokal: "/Users/beispiel/Movies/RefineOwl/Beispielfilm (2010) 2160p_vt.mkv", fortsetzbar: true))
    fensterBild(ProblemBlatt(e: film, m: m), "10d-problem-zieldatei", dunkel: false)
    film.stand = .problem(pProgramm)
    fensterBild(VStack(alignment: .leading, spacing: 16) { ProblemInhalt(e: film, p: pProgramm, technikOffen: true); ProblemKnoepfe(e: film, m: m) }
                    .padding(24).frame(width: 560), "10c-problem-technik-offen", dunkel: false)
    m.zustand = .fehler
    speichern("11-fehler-einzelfilm", m)
    // Liste: Speicher nicht erreichbar
    let w1 = eintrag("Beispielserie.S01E05.mkv", .problem(pHaengt)), w2 = eintrag("Beispielserie.S01E06.mkv", .problem(pHaengt))
    viele[24].stand = w1.stand; viele[25].stand = w2.stand
    m.liste = viele; m.stapel = .laeuft; m.zustand = .kodiere
    viele[12].stand = .kodieren; viele[12].lauf = lk
    speichern("12-status-liste-speicher-weg", m)
    // Auswahl: Liste mit gewaehltem Problem-Film, einzelner Film mit Kreuz, Zielwarnung FAT32
    m.zustand = .auswahl; m.stapel = .ruht
    viele[24].stand = .problem(pProgramm); m.auswahlID = viele[24].id
    speichern("13-auswahl-liste-problem", m)
    // 1.6.0: fertiger Film nach einem Neustart angeklickt (kein FilmInfo, keine Schritte), Auswahl und angehaltene Liste
    let alt = Eintrag(quelle: URL(fileURLWithPath: "/Volumes/Serien/Beispielserie/Beispielserie.S01E00.mkv", isDirectory: false))
    alt.stand = .fertig; alt.ergebnisZiel = URL(fileURLWithPath: "/Volumes/Serien fertig/Beispielserie.S01E00_vt.mkv", isDirectory: false)
    alt.ergebnisBytes = 1_830_000_000; alt.ergebnisSekunden = 1260; alt.protokollPfad = "/tmp/x.log"
    m.liste = [alt] + viele; m.auswahlID = alt.id
    speichern("17-auswahl-fertiger-film", m)
    m.zustand = .kodiere; m.stapel = .angehalten(String(localized: "nach diesem Film angehalten"))
    let standVorher = viele.map { $0.stand }
    for e in viele where e.stand.laeuft || e.stand == .kodiert { e.stand = .bereit }
    fensterBild(ListenStatus(m: m, gewaehltID: alt.id), "18-status-angehalten-fertiger-film", dunkel: false)
    for (e, st) in zip(viele, standVorher) { e.stand = st }
    m.zustand = .auswahl; m.stapel = .ruht; m.liste = viele
    fensterBild(ChipFrageText(chip: "Apple M9 Max").padding(20).frame(width: 300), "19-chip-frage", dunkel: false)
    e1.stand = .bereit; e1.zielWarnung = String(localized: "„\("STICK")“ ist FAT32: Dateien über 4 GB passen dort nicht")
    m.liste = [e1]; m.auswahlID = e1.id; m.zielOrdner = URL(fileURLWithPath: "/Volumes/STICK/Filme", isDirectory: true)
    speichern("14-auswahl-einzelfilm-fat32", m)
    m.zielOrdner = nil; e1.zielWarnung = nil
    // Einzelfilm, Zieldatei gibt es schon: Frage offen, dann mit "Abbrechen" geschlossen (Hinweis bleibt, Klick fragt wieder - 1.4.0 C1)
    let zo = NSTemporaryDirectory() + "vtvorschau-zielfrage"   // echter Ordner mit vorhandener Zieldatei (die Zielpruefung bestaetigt sie)
    try? FileManager.default.createDirectory(atPath: zo, withIntermediateDirectories: true)
    FileManager.default.createFile(atPath: zo + "/Beispielfilm (2010) 2160p_vt.mkv", contents: Data())
    m.zielOrdner = URL(fileURLWithPath: zo, isDirectory: true)
    e1.zielDatei = URL(fileURLWithPath: zo + "/Beispielfilm (2010) 2160p_vt.mkv", isDirectory: false)
    m.pruefeZiele(); warteKurz(3)
    speichern("16-auswahl-zielfrage", m)
    e1.zielFrageAus = true
    speichern("16b-auswahl-zielfrage-abgebrochen", m)
    try? FileManager.default.removeItem(atPath: zo)
    m.zielOrdner = nil; e1.zielFrageAus = false; e1.zielHinweis = nil; e1.zielDatei = nil
    let ea = Eintrag(quelle: URL(fileURLWithPath: "/Volumes/T7/Beispielfilm (2010) 2160p.mkv", isDirectory: false))
    ea.analyseText = String(localized: "Schwarze Balken: Stelle \(7) von \(20)"); ea.analyseAnteil = 0.21
    m.liste = [ea]; m.auswahlID = ea.id; m.zustand = .analysiere
    speichern("15-analyse-abbrechen", m)
    // Schrittliste eines fertigen Films (alle abgehakt, auch Verschieben)
    var lf = l2; lf.schritt = .verschieben; lf.fertig = true; lf.schrittDauer = [.einlesen: 167, .kodieren: 4577, .zusammensetzen: 141, .pruefen: 80, .verschieben: 31]
    fensterBild(Schrittliste(l: lf).padding(20).frame(width: 620), "16-schritte-fertig", dunkel: false)
    // 1.4.1: kodiert, wartet auf den Abschluss (naechster Film wird eingelesen) - Kodieren abgehakt, naechster Schritt "wartet"
    var lw = l2; lw.schritt = .kodieren; lw.schrittAnteil = 1; lw.wartetAufTeil = true
    lw.schrittDauer = [.einlesen: 167, .sichern: 27, .kodieren: 3513]
    fensterBild(Schrittliste(l: lw).padding(20).frame(width: 620), "16c-schritte-wartet", dunkel: false)

    // Einstellungsfenster (echte Werte dieses Macs) - Form zeichnet ImageRenderer nicht -> echte AppKit-Ansicht abbilden
    m.werte.sprachen = ["de", "en"]
    fensterBild(AllgemeinReiter(m: m).frame(width: 720), "9-einstellungen-allgemein", dunkel: false)
    fensterBild(PresetReiter(m: m).frame(width: 720), "9b-einstellungen-preset-fest", dunkel: false)
    var eigenes = Preset.standard4K
    eigenes.id = "beispiel"; eigenes.name = String(localized: "\(Preset.standard4K.name) Kopie"); eigenes.qualitaet = 74
    eigenes.stufe = .eigene; eigenes.eigeneStaerke = 0.65; eigenes.ton = .alle; eigenes.untertitel = .alle
    m.vorschauPresets([eigenes])
    m.bearbeitetesPreset = "beispiel"
    fensterBild(PresetReiter(m: m).frame(width: 720), "9c-einstellungen-preset-eigenes", dunkel: true)
    fensterBild(PresetFormular(m: m, preset: eigenes).frame(width: 500), "9e-preset-formular", dunkel: false)
    fensterBild(SpeicherReiter(m: m).frame(width: 720), "9d-einstellungen-speicher", dunkel: false)
    // Liste mit zwei Aufloesungen: Leiste oben im Kasten, Preset mit Abweichung; Preset mit eigener Staerke
    let g4k = eintrag("Beispielfilm (2010) 2160p.mkv", .bereit, info: e1.info), g4k2 = eintrag("Beispielfilm (2014) 2160p.mkv", .bereit, info: e1.info)
    g4k.vorschau = e1.vorschau
    g4k.zielDatei = nil; g4k2.zielDatei = nil
    let gfhd = eintrag("Beispiel (1985) 1080p.mkv", .bereit, info: fhd(1)); gfhd.zielDatei = nil
    m.liste = [g4k, g4k2, gfhd]; m.auswahlID = g4k.id; m.zustand = .auswahl
    m.balkenWeg = false
    speichern("4g-auswahl-zwei-aufloesungen", m)
    m.presetWaehlen("beispiel", .uhd)
    speichern("4h-auswahl-eigenes-preset", m)
    m.vorschauPresets([]); m.werte.sprachen = [Einstellwerte.auswahl[0]]
    for k in ["sprachen", "sonstStandard", "zusatz", "fruehereZusaetze", "quelleInPapierkorb"] { UserDefaults.standard.removeObject(forKey: k) }
    // dieselbe Technik fuer die Auswahl: zeigt die echte Entrauschen-Auswahl (Segmente), die ImageRenderer nicht zeichnet
    m.liste = [e1]; e1.stand = .bereit; m.zustand = .auswahl
    fensterBild(Hauptinhalt(modell: m), "3c-auswahl-appkit", dunkel: false)
}
