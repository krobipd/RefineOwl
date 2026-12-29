// vtk - Kommandozeile zu VTCore (Kodieren ohne Oberflaeche, Pruefungen).
import Foundation
import VTCore

let VERSION = "(vtk)"   // die Fassung steht nur in build.sh
let hilfe = """
Aufruf: vtk <film.mkv> [--mittel | --stark | --auto | --kein-entrauschen] [--dv] [--nur-anzeigen] [--ton 1,2] [--untertitel 10|keine]
            [--ziel <datei.mkv>] [--kein-zuschnitt] [--segmente N] [--behalten] [--qualitaet 30-90] [--staerke 0,05-1]
            [--sprachen de,en] [--sonst-standard] [--ton-wahl bestePlus51|beste|alle] [--untertitel-wahl erzwungen|alle|keine]
"""
var opt = Optionen()
var quelle: String?
var it = CommandLine.arguments.dropFirst().makeIterator()
var stufen = 0
var altePartTest: String?
while let a = it.next() {
    switch a {
    case "--mittel": opt.stufe = .mittel; stufen += 1
    case "--stark": opt.stufe = .stark; stufen += 1
    case "--auto": opt.stufe = .auto; stufen += 1
    case "--kein-entrauschen": opt.stufe = .aus; stufen += 1
    case "--dv": opt.dv = true
    case "--kein-zuschnitt": opt.zuschnitt = false
    case "--nur-anzeigen": opt.nurAnzeigen = true
    case "--behalten": opt.behalten = true
    case "--alte-part": altePartTest = it.next()   // Pruefung P7: gemerkte .part-Datei eines frueheren Versuchs
    case "--segmente": opt.segmente = Int(it.next() ?? "") ?? SEGMENTE
    case "--ton": opt.ton = (it.next() ?? "").split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
    case "--untertitel": opt.untertitel = it.next()
    case "--ziel": opt.ziel = it.next()
    case "--qualitaet": opt.qualitaet = Double(it.next() ?? "").map { $0 / 100 }
    case "--staerke": opt.stufe = .eigene; stufen += 1; opt.eigeneStaerke = Double((it.next() ?? "").replacingOccurrences(of: ",", with: ".")) ?? 0.7
    case "--sprachen": opt.sprachen = (it.next() ?? "").split(separator: ",").map { sprachCode(String($0)) }
    case "--sonst-standard": opt.sonstStandard = true
    case "--ton-wahl": opt.tonWahl = TonWahl(rawValue: it.next() ?? "") ?? .bestePlus51
    case "--untertitel-wahl": opt.untertitelWahl = UntertitelWahl(rawValue: it.next() ?? "") ?? .erzwungen
    case "-h", "--help": print(hilfe); exit(0)
    case "--ablage":   // Pruefung P1 (1.4.0): Ablageorte, wie macOS sie liefert
        print("daten \(Ablage.daten.path)\nprotokolle \(Ablage.protokolle.path)\nnicht-verschoben \(Platz.nichtVerschoben)\nzwischen \(Platz.wurzel)")
        let t = Tempospeicher.geltend(), e = Erfahrungsspeicher.lesen()
        print("tempo \(t.map { "\($0.abschnitte) Abschnitte, \($0.herkunft)" } ?? "keins")")
        print("erfahrung durchsatz \(e.durchsatz.count), einlesen \(e.einlesen.count), schreiben \(e.schreiben.count), nacharbeit \(e.nacharbeit.map { String(format: "%.1f", $0) } ?? "-")"); exit(0)
    default:
        if a.hasPrefix("--") || quelle != nil { FileHandle.standardError.write((hilfe + "\n").data(using: .utf8)!); exit(2) }
        quelle = a
    }
}
guard let q = quelle, stufen <= 1 else { FileHandle.standardError.write((hilfe + "\n").data(using: .utf8)!); exit(2) }
// ohne --segmente: die Abschnittszahl dieses Macs (gemessen oder aus der Tempo-Liste), sonst Standard
if !CommandLine.arguments.contains("--segmente"), let t = Tempospeicher.geltend() { opt.segmente = t.abschnitte }

let fmt = DateFormatter(); fmt.locale = Locale(identifier: "en_US_POSIX"); fmt.dateFormat = "yyyyMMdd-HHmmss"
let stamp = fmt.string(from: Date())
let tStart = Date()
let logDir = Ablage.protokolle.path
try? FileManager.default.createDirectory(atPath: logDir, withIntermediateDirectories: true)
let base = ((q as NSString).lastPathComponent as NSString).deletingPathExtension
let protokoll = Protokoll(pfad: "\(logDir)/\(stamp)-\(String(base.prefix(60))).log", aufZeile: { print($0); fflush(stdout) })

let hier = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().deletingLastPathComponent()
let vtenc = hier.appendingPathComponent("vtenc").path

do {
    try sicherstellenWerkzeuge { protokoll.log($0) }
    if !FileManager.default.isExecutableFile(atPath: vtenc) { throw VTFehler("vtenc fehlt neben vtk (\(vtenc))") }
    let k = Kodierer(quelle: q, optionen: opt, protokoll: protokoll, vtenc: vtenc, version: VERSION, stamp: stamp)
    k.altePart = altePartTest
    try k.analysiere()
    if opt.nurAnzeigen { protokoll.log("nur anzeigen - fertig."); exit(0) }
    _ = try k.kodiere(start: tStart)
} catch let e as VTFehler {
    if !e.protokolliert && e.art != .abgebrochen { protokoll.log("FEHLER: " + e.text) }   // Teile schreiben ihre Fehler selbst
    exit(1)
} catch {
    protokoll.log("FEHLER: \(error)")
    exit(1)
}
