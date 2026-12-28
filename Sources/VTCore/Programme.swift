// Programme starten, auf sie warten und sie abbrechen.
import Foundation
import CryptoKit
import Darwin

/// Laufende Programme, damit "Abbrechen" sie beenden kann.
/// Abbrechen: jede Gruppe kennt ihre laufenden Programme. CLI und Einzelfilm nutzen `shared`; im Stapel laeuft jeder
/// Teilablauf mit eigener Gruppe (`fuer { }`), damit z. B. ein vorab eingelesener Film einzeln verworfen werden kann.
/// Der Code darunter fragt `Abbruch.aktuell` = Gruppe des laufenden Threads (Teilablaeufe sind synchron, ein Thread).
public final class Abbruch: @unchecked Sendable {
    public static let shared = Abbruch()
    public init() {}
    public static var aktuell: Abbruch { (Thread.current.threadDictionary["vtAbbruch"] as? Abbruch) ?? shared }
    public func fuer<T>(_ arbeit: () throws -> T) rethrows -> T {
        let d = Thread.current.threadDictionary
        let alt = d["vtAbbruch"]
        d["vtAbbruch"] = self
        defer { d["vtAbbruch"] = alt }
        return try arbeit()
    }
    private let lock = NSLock()
    private var aktive: [ObjectIdentifier: Process] = [:]
    private var beendet = false
    public var abgebrochen: Bool { lock.withLock { beendet } }
    /// Programm anmelden; ist schon abgebrochen, wird es sofort beendet (sonst liefe ein nach "Abbrechen" gestartetes weiter)
    public func an(_ p: Process) {
        lock.lock(); aktive[ObjectIdentifier(p)] = p; let ab = beendet; lock.unlock()
        if ab && p.isRunning { p.terminate() }
    }
    public func ab(_ p: Process) { lock.lock(); aktive[ObjectIdentifier(p)] = nil; lock.unlock() }
    public func zuruecksetzen() { lock.lock(); beendet = false; lock.unlock() }
    public func abbrechen() {
        lock.lock(); beendet = true; let ps = Array(aktive.values); lock.unlock()
        for p in ps where p.isRunning { p.terminate() }
    }
    public func pruefe() throws { if abgebrochen { throw VTFehler("abgebrochen", art: .abgebrochen) } }
    /// Warten, bis das Signal kommt; false = vorher abgebrochen. Keine eigene Zeitgrenze - die 0,2 s sind nur, wie oft nach "Abbrechen" geschaut wird
    public func warte(auf signal: DispatchSemaphore) -> Bool {
        while signal.wait(timeout: .now() + 0.2) == .timedOut { if abgebrochen { return false } }
        return true
    }
}

/// Auf eine Dateiabfrage warten (fileExists, Groesse, Laufwerk ...), solange macOS wartet - ohne eigene Zeitgrenze. Die Abfrage
/// laeuft in einem eigenen Faden: auf einem haengenden Speicher blockiert schon das Nachschauen (gemessen 11.12.). Abbrechen
/// beendet das Warten sofort (nil); der Faden endet, wenn macOS ihn freigibt. Ersetzt die drei frueheren Faden-Helfer.
public func warteAuf<T: Sendable>(_ abbruch: Abbruch = Abbruch.aktuell, _ arbeit: @escaping @Sendable () -> T) -> T? {
    let fertig = DispatchSemaphore(value: 0), ergebnis = Geschuetzt<T?>(nil)
    Thread { let r = arbeit(); ergebnis.aendern { $0 = r }; fertig.signal() }.start()
    return abbruch.warte(auf: fertig) ? ergebnis.wert : nil
}

/// Blockierende Arbeit (Programme, Dateizugriffe, Warten auf macOS) in einem eigenen Faden statt im gemeinsamen Faden-Vorrat
/// von Swift Concurrency: der hat nur so viele Faeden wie Kerne, blockierte Faeden legten sonst alle weiteren Schritte still
/// (Apple, WWDC21 "Swift concurrency: Behind the scenes"). Bis 1.3.2 lief diese Arbeit in Task.detached.
public func imEigenenFaden<T: Sendable>(_ arbeit: @escaping @Sendable () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { (c: CheckedContinuation<T, Error>) in
        Thread { c.resume(with: Result { try arbeit() }) }.start()
    }
}

public enum Werkzeuge {
    /// Suchpfad: Homebrew zuerst, dann ~/.local/bin, dann der bestehende PATH.
    private static let pfade = Geschuetzt({
        let alt = (ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin").split(separator: ":").map(String.init)
        return ["/opt/homebrew/bin", NSHomeDirectory() + "/.local/bin"] + alt
    }())
    static var suchpfad: [String] { pfade.wert }

    /// Ordner von Homebrew in den Suchpfad aufnehmen (brew kann woanders liegen)
    public static func suchpfadErgaenzen(_ brew: String) {
        let dir = (brew as NSString).deletingLastPathComponent
        pfade.aendern { if !$0.contains(dir) { $0.insert(dir, at: 0) } }
    }

    public static func finde(_ name: String) -> String? {
        if name.hasPrefix("/") { return FileManager.default.isExecutableFile(atPath: name) ? name : nil }
        for d in suchpfad {
            let p = (d as NSString).appendingPathComponent(name)
            if FileManager.default.isExecutableFile(atPath: p) { return p }
        }
        return nil
    }

    static func url(_ name: String) throws -> URL {
        guard let p = finde(name) else { throw VTFehler("Werkzeug fehlt: \(name)", anzeige: "Werkzeug fehlt: \(name)", art: .werkzeug, programm: name) }
        return URL(fileURLWithPath: p)
    }

    static var umgebung: [String: String] {
        var e = ProcessInfo.processInfo.environment
        e["PATH"] = suchpfad.joined(separator: ":")
        return e
    }
}

extension Process {
    /// Programm mit Argumenten, Suchpfad der App und ohne Eingabe - noch nicht gestartet. Ohne "/" im Namen aus dem Suchpfad.
    static func programm(_ args: [String]) throws -> Process {
        let p = Process()
        p.executableURL = try Werkzeuge.url(args[0]); p.arguments = Array(args.dropFirst())
        p.environment = Werkzeuge.umgebung; p.standardInput = FileHandle.nullDevice
        return p
    }
}

public struct Lauf {
    public let status: Int32
    public let daten: Data
    public let fehlerDaten: Data
    public var ausgabe: String { String(decoding: daten, as: UTF8.self) }
    public var fehlerText: String { String(decoding: fehlerDaten, as: UTF8.self) }
}

func ende(_ s: String, _ n: Int) -> String { s.count > n ? String(s.suffix(n)) : s }

/// Programm starten, Ausgaben mitlesen (beide Rohre gleichzeitig, sonst haengt es bei grossen Ausgaben). Gewartet wird, solange
/// das Programm laeuft - ohne eigene Zeitgrenze (ein langsamer Speicher ist langsam, nicht kaputt). Abbrechen
/// beendet das Warten sofort, auch wenn das Programm an einem haengenden Speicher festsitzt (es endet, wenn macOS es freigibt);
/// nach Abbrechen startet kein Programm mehr. `speicher: true` bei Aufrufen auf Quelle oder Ziel: enthaelt die Fehlerausgabe einen
/// Speicherfehler von macOS (Tabelle Speicherfehler), heisst der Fehler nichtErreichbar/haengt statt Programmfehler.
@discardableResult
public func lauf(_ args: [String], pruefen: Bool = true, speicher: Bool = false) throws -> Lauf {
    let abbruch = Abbruch.aktuell
    try abbruch.pruefe()
    let p = try Process.programm(args)
    let o = Pipe(), e = Pipe()
    p.standardOutput = o; p.standardError = e
    try p.run()
    abbruch.an(p)   // "Abbrechen" beendet jedes laufende Programm, nicht nur vtenc
    defer { abbruch.ab(p) }
    let ausgabe = Geschuetzt(Data()), fehler = Geschuetzt(Data()), gelesen = DispatchSemaphore(value: 0)
    for (rohr, ziel) in [(o, ausgabe), (e, fehler)] {
        DispatchQueue.global().async { let d = (try? rohr.fileHandleForReading.readToEnd()) ?? Data(); ziel.aendern { $0 = d }; gelesen.signal() }
    }
    for _ in 0..<2 where !abbruch.warte(auf: gelesen) { throw VTFehler("abgebrochen", art: .abgebrochen) }
    p.waitUntilExit()
    let r = Lauf(status: p.terminationStatus, daten: ausgabe.wert, fehlerDaten: fehler.wert)
    // Aufruf auf Quelle/Ziel: ein Speicherfehler von macOS zaehlt auch bei Fehlercode 0 (ffmpeg endet nach Lesefehlern mit 0)
    if speicher, let art = Speicherfehler.art(text: r.fehlerText) {
        let name = (args[0] as NSString).lastPathComponent
        throw VTFehler("\(name): Quelle nicht vollstaendig lesbar", art: art, programm: name,
                       details: ende(r.fehlerText.trimmingCharacters(in: .whitespacesAndNewlines), 1500))
    }
    if pruefen && r.status != 0 {
        try abbruch.pruefe()   // beendet durch Abbrechen -> Abbruch, kein Programmfehler
        let name = (args[0] as NSString).lastPathComponent
        throw VTFehler("\(name) fehlgeschlagen (Fehlercode \(r.status))", art: (speicher ? Speicherfehler.art(text: r.fehlerText) : nil) ?? .programm,
                       programm: name, details: ende((r.fehlerText + r.ausgabe).trimmingCharacters(in: .whitespacesAndNewlines), 1500))
    }
    return r
}

/// a | b; Fehlertexte in <logname>.a und <logname>.b. Liefert (Status a, Status b).
public func rohr(_ a: [String], _ b: [String], _ logname: String) throws -> (Int32, Int32) {
    FileManager.default.createFile(atPath: logname + ".a", contents: nil)
    FileManager.default.createFile(atPath: logname + ".b", contents: nil)
    guard let ea = FileHandle(forWritingAtPath: logname + ".a"), let eb = FileHandle(forWritingAtPath: logname + ".b") else {
        throw VTFehler("Protokolldatei \(logname) nicht anlegbar", art: .intern)
    }
    defer { try? ea.close(); try? eb.close() }
    let pa = try Process.programm(a), pb = try Process.programm(b)
    let r = Pipe()
    pa.standardOutput = r; pa.standardError = ea
    pb.standardInput = r; pb.standardOutput = eb; pb.standardError = eb
    try pa.run(); try pb.run()
    Abbruch.aktuell.an(pa); Abbruch.aktuell.an(pb)
    defer { Abbruch.aktuell.ab(pa); Abbruch.aktuell.ab(pb) }
    pb.waitUntilExit(); pa.waitUntilExit()
    return (pa.terminationStatus, pb.terminationStatus)
}

/// Macht aus der stueckweisen Ausgabe eines Programms ganze Zeilen
public final class Zeilenleser: Sendable {
    private let rest = Geschuetzt(Data())
    public init() {}
    public func dazu(_ d: Data) -> [String] {
        rest.aendern { p in
            p.append(d)
            var zeilen: [String] = []
            while let nl = p.firstIndex(of: 0x0A) {
                zeilen.append(String(decoding: p[p.startIndex..<nl], as: UTF8.self))
                p.removeSubrange(p.startIndex...nl)
            }
            return zeilen
        }
    }
}

/// Programm mit Fortschrittszeilen auf stdout (Einlesen von der Quelle). Keine eigene Zeitgrenze: gewartet wird, solange
/// das Programm laeuft (ein langsamer Speicher ist langsam, nicht kaputt). Abbrechen beendet das Warten sofort,
/// auch wenn das Programm an einem haengenden Speicher festsitzt. Scheitert es, entscheidet die Fehlerausgabe (Tabelle
/// Speicherfehler), ob es ein Speicherfehler ist; ihr Rest wird nach Programmende noch gelesen (die letzte Zeile ist die von
/// macOS - bis 1.3.0 konnte sie verloren gehen).
/// Liefert die Fehlerausgabe des Programms (Hinweise wie "File ended prematurely" bei Fehlercode 0).
@discardableResult
func laufMitFortschritt(_ args: [String], testHaengen wo: String? = nil, zeile: @escaping @Sendable (String) -> Void) throws -> String {
    let name = (args[0] as NSString).lastPathComponent
    let abbruch = Abbruch.aktuell
    try abbruch.pruefe()
    let pr = try Process.programm(args)
    let o = Pipe(), e = Pipe()
    pr.standardOutput = o; pr.standardError = e
    let zeilen = Zeilenleser(), fehler = Geschuetzt(Data()), einfrieren = Geschuetzt(wo.map { Testschalter.haengen($0) } ?? false)
    o.fileHandleForReading.readabilityHandler = { h in
        let d = h.availableData
        if d.isEmpty { return }
        if einfrieren.aendern({ let jetzt = $0; $0 = false; return jetzt }) { kill(pr.processIdentifier, SIGSTOP) }   // Test: Programm einfrieren
        zeilen.dazu(d).forEach(zeile)
    }
    e.fileHandleForReading.readabilityHandler = { h in
        let d = h.availableData
        fehler.aendern { $0.append(d); if $0.count > 65536 { $0 = $0.suffix(32768) } }
    }
    defer { for r in [o, e] { r.fileHandleForReading.readabilityHandler = nil } }
    let fertig = DispatchSemaphore(value: 0)
    pr.terminationHandler = { _ in fertig.signal() }
    try pr.run()
    abbruch.an(pr)
    defer { abbruch.ab(pr) }
    if !abbruch.warte(auf: fertig) { throw VTFehler("abgebrochen", art: .abgebrochen) }
    o.fileHandleForReading.readabilityHandler = nil
    e.fileHandleForReading.readabilityHandler = nil
    let rest = (try? e.fileHandleForReading.readToEnd()) ?? Data()   // Programm ist beendet: Rest der Fehlerausgabe nachlesen
    let fehlerText = String(decoding: fehler.wert + rest, as: UTF8.self)
    try abbruch.pruefe()
    // Speicherfehler auch bei Fehlercode 0: ffmpeg beendet sich nach einem Lesefehler mitten im Film ("Error during demuxing:
    // Input/output error") mit 0 und hinterlaesst eine abgeschnittene Kopie (gemessen 11.12., Laufwerk beim Einlesen abgezogen)
    if let art = Speicherfehler.art(text: fehlerText) {
        throw VTFehler("\(name): Quelle nicht vollstaendig lesbar", art: art, programm: name,
                       details: ende(fehlerText.trimmingCharacters(in: .whitespacesAndNewlines), 1500))
    }
    if pr.terminationStatus != 0 {
        throw VTFehler("\(name) fehlgeschlagen (Fehlercode \(pr.terminationStatus))", art: .programm,
                       programm: name, details: ende(fehlerText.trimmingCharacters(in: .whitespacesAndNewlines), 1500))
    }
    return fehlerText
}

public func sha256(_ pfad: String) throws -> String {
    guard let h = FileHandle(forReadingAtPath: pfad) else { throw VTFehler("nicht lesbar: \(pfad)", art: .intern) }
    defer { try? h.close() }
    var s = SHA256()
    while let d = try h.read(upToCount: 1 << 22), !d.isEmpty { s.update(data: d) }
    return s.finalize().map { String(format: "%02x", $0) }.joined()
}
