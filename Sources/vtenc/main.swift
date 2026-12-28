// vtenc: Ablauf eines Aufrufs. Schalter und Hintergruende: Aufruf.swift
import Foundation

let aufruf = Aufruf(Array(CommandLine.arguments.dropFirst()))
let quelle = await Quelle(aufruf)
let aufteilung = Aufteilung(aufruf, quelle)
let anzahl = aufteilung.teile.count
log(String(format: "vtenc: %dx%d%@, %.3f fps, Filter %@, Qualitaet %.2f, %d Abschnitt(e)%@", quelle.w, quelle.h,
           quelle.zuschnitt.noetig ? " (aus \(quelle.quellW)x\(quelle.quellH) zugeschnitten)" : "", quelle.fps,
           aufruf.filtern ? String(format: "%.2f", aufruf.staerke) : "aus", aufruf.qualitaet, anzahl,
           aufteilung.zaehlen ? ", \(aufruf.bereich != nil ? "Bereich " : "")\(aufteilung.bilder) Bilder" : ""))

let fortschritt = Fortschritt(mitteVon: aufruf.bereich != nil ? aufteilung.bilder : nil)
let abschnitte = aufteilung.teile.map { Abschnitt(aufruf, quelle, $0, fortschritt) }
for a in abschnitte { await a.vorbereiten() }   // Filter nacheinander einrichten

let beginn = Date()
@Sendable func melden(_ fertig: Int, _ sekunden: Double) {
    log(String(format: "FORTSCHRITT %d %d %.1f", fertig, aufteilung.bilder, Double(fertig) / max(sekunden, 0.001)))
}
let uhr = Task.detached {
    var zuletzt = beginn, zuletztApp = beginn
    while true {
        do { try await Task.sleep(for: .milliseconds(500)) } catch { return }   // beendet
        let jetzt = Date(), n = fortschritt.fertig, vergangen = jetzt.timeIntervalSince(beginn)
        if aufruf.fortschritt && jetzt.timeIntervalSince(zuletztApp) >= 1 { zuletztApp = jetzt; melden(n, vergangen) }
        guard jetzt.timeIntervalSince(zuletzt) >= 10 else { continue }
        zuletzt = jetzt
        let tempo = Double(n) / max(vergangen, 0.001)
        if aufteilung.zaehlen {
            log(String(format: "  Bild %d/%d  %.1f fps  noch ~%d min", n, aufteilung.bilder, tempo, Int(Double(max(aufteilung.bilder - n, 0)) / max(tempo, 0.001) / 60 + 0.5)))
        } else {
            log(String(format: "  Bild %d  %.1f fps", n, tempo))
        }
    }
}
let laeufe = abschnitte.map { a in Task.detached { await a.laufen() } }
var ergebnisse: [Abschnitt.Ergebnis] = []
for l in laeufe { ergebnisse.append(await l.value) }
uhr.cancel()

let sekunden = Date().timeIntervalSince(beginn)
let bilder = ergebnisse.reduce(0) { $0 + $1.bilder }
if aufruf.fortschritt { melden(bilder, sekunden) }   // Schlussstand (die Uhr oben meldet nur jede Sekunde)
if aufteilung.zaehlen && bilder != aufteilung.bilder { fail("kodiert \(bilder) statt \(aufteilung.bilder) Bilder") }
for t in aufteilung.teile { print("DATEI \(t.datei)") }   // eigene Zeilen: Pfade koennen Leerzeichen enthalten
for t in aufteilung.teile { if let m = t.messdatei { print("MESSDATEI \(m)") } }

// groesste Abweichung eines Bilds vom gleichmaessigen Raster (s): schwankende Bildrate oder spaeter Beginn
let zeiten = ergebnisse.flatMap(\.zeiten)
let abweichung = zeiten.enumerated().reduce(0.0) { max($0, abs($1.element - Double($1.offset) / quelle.fps)) }
if let ziel = aufruf.zeiten {
    let text = "# timestamp format v2\n" + zeiten.map { String(format: "%.6f", ($0 + aufruf.versatz) * 1000) }.joined(separator: "\n") + "\n"
    do { try text.write(toFile: ziel, atomically: true, encoding: .utf8) } catch { fail("Zeitstempel-Datei: \(error.localizedDescription)") }
}
print(String(format: "ERGEBNIS bilder=%d sekunden=%.1f fps=%.1f breite=%d hoehe=%d erste_pts=%.6f letzte_pts=%.6f segmente=%d abweichung=%.6f",
             bilder, sekunden, Double(bilder) / sekunden, quelle.w, quelle.h, ergebnisse.first!.erstePTS.seconds, ergebnisse.last!.letztePTS.seconds,
             anzahl, abweichung) + (fortschritt.tempoMitte.map { String(format: " fps_mitte=%.1f", $0) } ?? ""))
