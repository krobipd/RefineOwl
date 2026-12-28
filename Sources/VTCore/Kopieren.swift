// Die fertige Datei ans Ziel bringen: Ziel pruefen, kopieren, umbenennen; Schreibfehler einteilen.
import Foundation

extension Kodierer {
    /// Fertige Datei ans Ziel - EINE Funktion fuer den normalen Ablauf und fuer "Fortsetzen" einer fertigen Datei (bis 1.3.0
    /// zweimal vorhanden, die zweite mit eigener 60-s-Grenze). Vorab: Ziel erreichbar, beschreibbar, FAT32, Platz, Zieldatei
    /// schon da. Kopie in eine eigene .part-Datei (je Versuch ein Name), dann umbenennen. Eine vorhandene Zieldatei wird nur mit
    /// `ersetzen` ersetzt ("Ersetzen" in der App); sonst verweigert macOS das Umbenennen selbst (moveItem, keine Luecke zwischen
    /// Pruefen und Schreiben) -> zielVorhanden, die App fragt. Bis 1.3.0 wurde sie hier ohne Rueckfrage geloescht (gefunden 11.12.).
    /// Keine eigene Zeitgrenze; Abbrechen beendet das Warten sofort.
    /// `altePart`/`partMerken`: siehe Kodierer.altePart - nur genau die gemerkte .part-Datei dieses Films wird geloescht.
    public static func insZiel(_ von: String, _ ziel: String, ersetzen: Bool, altePart: String? = nil, partMerken: (@Sendable (String?) -> Void)? = nil,
                               fortschritt: @escaping @Sendable (Double) -> Void) throws -> Int64 {
        let abgebrochen = VTFehler("abgebrochen", art: .abgebrochen)
        let ordner = (ziel as NSString).deletingLastPathComponent
        let bytes = Platz.groesse(von)   // lokale Datei
        if Testschalter.haengen("zielpruefung") {   // Testschalter: die Zielpruefung haengt (Test "Abbrechen wartet nicht")
            _ = warteAuf(Abbruch.aktuell, { () -> Bool in while true { sleep(3600) } })
            throw abgebrochen
        }
        if let zp = try ZielProblem.pruefe(ordner: ordner, bytes: bytes) {
            switch zp {
            case .nichtErreichbar: throw VTFehler("Zielordner nicht erreichbar", art: .nichtErreichbar)
            case .schreibgeschuetzt: throw VTFehler("Zielordner schreibgeschuetzt", art: .zielUngeeignet)
            case .zuGrossFuerFat32:
                var f = VTFehler("Datei zu gross fuer das Dateisystem des Ziels (FAT32: hoechstens 4 GB)", art: .zielUngeeignet); f.fat32 = true
                throw f
            case .voll(let frei, let braucht): throw VTFehler("Ziel voll: \(Platz.gb(frei)) frei, gebraucht \(Platz.gb(braucht))", art: .zielVoll)
            }
        }
        let zielVorhanden = VTFehler("Ziel existiert schon: " + ziel, anzeige: "Das Ziel gibt es schon: \(ziel)", art: .zielVorhanden)
        if !ersetzen {   // vor dem Kopieren fragen, nicht erst nach Minuten Kopierzeit
            guard let da = warteAuf(Abbruch.aktuell, { FileManager.default.fileExists(atPath: ziel) }) else { throw abgebrochen }
            if da { throw zielVorhanden }
        }
        if let alt = altePart, alt != ziel {
            guard warteAuf(Abbruch.aktuell, { () -> Bool in try? FileManager.default.removeItem(atPath: alt); return true }) != nil else { throw abgebrochen }
        }
        let part = (ordner as NSString).appendingPathComponent(Platz.passenderName((ziel as NSString).lastPathComponent, ".vt-" + String(UUID().uuidString.prefix(8)) + ".part", bytes: 250))
        partMerken?(part)
        do {
            try kopiereUeberwacht(von, part, fortschritt: fortschritt)
            guard let g1 = warteAuf(Abbruch.aktuell, { Platz.groesse(part) }) else { throw abgebrochen }
            if g1 != bytes { throw VTFehler("Kopie unvollstaendig (\(g1) statt \(bytes) Bytes)", art: .nichtErreichbar) }
            guard let fehler = warteAuf(Abbruch.aktuell, { umbenennen(part, ziel, ersetzen: ersetzen) }) else { throw abgebrochen }
            if let f = fehler { throw schreibArt(f) == .zielVorhanden ? zielVorhanden : schreibFehler(f) }
            partMerken?(nil)
            return g1
        } catch {
            // .part im Hintergrund wegraeumen - auf einem haengenden Speicher wuerde das selbst haengen
            DispatchQueue.global().async { try? FileManager.default.removeItem(atPath: part) }
            throw error
        }
    }

    /// Ersetzen: die alte Datei erst beiseite, dann die neue an ihren Platz, dann die alte weg. Scheitert das Umbenennen, kommt
    /// die alte zurueck (bis 1.4.4 war sie dann schon geloescht).
    private static func umbenennen(_ part: String, _ ziel: String, ersetzen: Bool) -> Error? {
        let fm = FileManager.default, alt = part + ".alt"
        do {
            let beiseite = ersetzen && fm.fileExists(atPath: ziel)
            if beiseite { try fm.moveItem(atPath: ziel, toPath: alt) }
            do { try fm.moveItem(atPath: part, toPath: ziel) } catch {
                if beiseite { try? fm.moveItem(atPath: alt, toPath: ziel) }
                throw error
            }
            if beiseite { try? fm.removeItem(atPath: alt) }
            return nil
        } catch { return error }
    }

    /// Kopie in einem eigenen Faden. Keine eigene Zeitgrenze: gewartet wird, solange macOS schreibt. Abbrechen beendet das
    /// Warten sofort, auch wenn das Schreiben gerade haengt; der Faden hoert beim naechsten Stueck auf und raeumt seine eigene
    /// .part-Datei weg.
    public static func kopiereUeberwacht(_ von: String, _ nach: String, fortschritt: @escaping @Sendable (Double) -> Void) throws {
        let ergebnis = Geschuetzt<Result<Void, Error>?>(nil), weiter = Geschuetzt(true), fertig = DispatchSemaphore(value: 0)
        let haengenTesten = Testschalter.haengen("verschieben")
        Thread {
            let r = Result<Void, Error> {
                try kopiereDatei(von, nach, weiter: { weiter.wert }) { a in
                    fortschritt(a)
                    if haengenTesten { while weiter.wert { usleep(200_000) } }   // Test: Schreiben haengt
                }
            }
            if case .failure = r { try? FileManager.default.removeItem(atPath: nach) }
            ergebnis.aendern { $0 = r }
            fertig.signal()
        }.start()
        if !Abbruch.aktuell.warte(auf: fertig) { weiter.aendern { $0 = false }; throw VTFehler("abgebrochen", art: .abgebrochen) }
        try ergebnis.wert!.get()
    }

    /// Datei in 16-MB-Stuecken kopieren (Fortschritt, Abbruch). Schreibfehler werden nach Art gemeldet (Ziel voll,
    /// schreibgeschuetzt, Datei zu gross fuer FAT32, sonst nicht erreichbar); ein Autorelease-Pool je Stueck haelt den
    /// Speicher flach.
    public static func kopiereDatei(_ von: String, _ nach: String, weiter: () -> Bool = { true }, fortschritt: (Double) -> Void) throws {
        guard let ein = FileHandle(forReadingAtPath: von) else { throw VTFehler("nicht lesbar: \(von)", art: .intern) }
        do { try Data().write(to: URL(fileURLWithPath: nach)) } catch { try? ein.close(); throw schreibFehler(error) }
        guard let aus = FileHandle(forWritingAtPath: nach) else { try? ein.close(); throw VTFehler("Ziel nicht beschreibbar: \(nach)", art: .zielUngeeignet) }
        defer { try? ein.close(); try? aus.close() }
        let gesamt = Double(((try? FileManager.default.attributesOfItem(atPath: von)[.size]) as? NSNumber)?.int64Value ?? 1)
        var kopiert = 0.0, fertig = false
        while !fertig {
            try Abbruch.aktuell.pruefe()
            if !weiter() { throw VTFehler("abgebrochen", art: .abgebrochen) }
            try autoreleasepool {
                guard let d = try ein.read(upToCount: 16 << 20), !d.isEmpty else { fertig = true; return }
                do { try aus.write(contentsOf: d) } catch { throw schreibFehler(error) }
                kopiert += Double(d.count)
            }
            fortschritt(min(0.99, kopiert / gesamt))   // fertig erst, wenn alles auf dem Ziel gesichert ist
        }
        do { try aus.synchronize() } catch { throw schreibFehler(error) }
        fortschritt(1)
    }

    /// POSIX-Fehlercode eines Schreibfehlers (direkt oder als Unterfehler)
    static func posixCode(_ e: Error) -> Int32? {
        let ns = e as NSError
        if ns.domain == NSPOSIXErrorDomain { return Int32(ns.code) }
        if let u = ns.userInfo[NSUnderlyingErrorKey] as? NSError, u.domain == NSPOSIXErrorDomain { return Int32(u.code) }
        return nil
    }

    /// Art eines Schreib-/Verschiebefehlers aus dem Fehlercode von macOS. Speicherfehler ueber dieselbe Tabelle wie bei den
    /// Programmen (Speicherfehler); ein unbekannter Fehler ist "unerwartet" (bis 1.3.0 hiess er "nicht erreichbar" und eine
    /// Nachfrage mit 5-s-Grenze korrigierte das - die Nachfrage gibt es nicht mehr).
    static func schreibArt(_ e: Error) -> FehlerArt {
        let ns = e as NSError, c = posixCode(e)
        if c == EEXIST || (ns.domain == NSCocoaErrorDomain && ns.code == NSFileWriteFileExistsError) { return .zielVorhanden }
        if c == ENOSPC || c == EDQUOT || (ns.domain == NSCocoaErrorDomain && ns.code == NSFileWriteOutOfSpaceError) { return .zielVoll }
        if c == EFBIG || c == EROFS || c == EACCES || c == EPERM
            || (ns.domain == NSCocoaErrorDomain && [NSFileWriteVolumeReadOnlyError, NSFileWriteNoPermissionError].contains(ns.code)) { return .zielUngeeignet }
        if let c = c, let art = Speicherfehler.art(code: c) { return art }
        return .intern
    }

    /// Schreibfehler als VTFehler (Text, Art, FAT32-Kennung) - eine Stelle statt vier
    static func schreibFehler(_ e: Error) -> VTFehler {
        var f = VTFehler(schreibText(e), art: schreibArt(e)); f.fat32 = posixCode(e) == EFBIG
        return f
    }

    static func schreibText(_ e: Error) -> String {
        let c = posixCode(e)
        if c == EFBIG { return "Datei zu gross fuer das Dateisystem des Ziels (FAT32: hoechstens 4 GB)" }
        return "Schreiben ans Ziel fehlgeschlagen: \(e.localizedDescription)" + (c.map { " (errno \($0))" } ?? "")
    }
}
