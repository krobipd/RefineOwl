// Speicherorte allgemein (interne SSD, externe Festplatte, USB-Stick,
// eingehaengte Freigabe): Quelle und Ziel koennen auf jedem Speicher liegen. Die App merkt sich je Pfad den Speicher
// (Name, Art, Kennung), prueft Erreichbarkeit nur im Hintergrund (warten, solange macOS wartet; Abbrechen beendet das
// Warten) und erkennt ungeeignete Ziele vorab.
// Gemessen (macOS 27): SMB-Freigabe -> lokal=false, keine UUID, Wiedereinhaenge-URL smb://<benutzer>@<server>/<freigabe>,
// Dateisystem smbfs; interner Speicher und externe SSD -> UUID, apfs.
import Foundation

public struct Speicher: Codable, Equatable, Sendable {
    public enum Art: String, Codable, Sendable { case netz, extern, intern }
    public var name: String          // Name wie im Finder ("Filme", "T7", "Macintosh HD")
    public var art: Art
    public var kennung: String       // UUID (lokale Laufwerke) bzw. Freigabe-Adresse ohne Benutzer (Netz)
    public var wurzel: String        // Einhaengepunkt
    public var dateisystem: String   // apfs, hfs, msdos (FAT32), exfat, ntfs, smbfs, nfs ...

    /// Speicher eines Pfads; nil, wenn er nicht eingehaengt ist. IM HINTERGRUND aufrufen - auf einer haengenden Freigabe
    /// blockiert schon das Nachschauen. Gibt es den Ordner noch nicht, zaehlt der naechste vorhandene Elternordner, aber nie
    /// ueber einen fehlenden Einhaengepunkt hinweg (sonst wuerde ein abgezogenes /Volumes/T7 zum internen Speicher).
    public static func von(_ pfad: String) -> Speicher? {
        var p = (pfad as NSString).standardizingPath
        while !FileManager.default.fileExists(atPath: p) {
            let eltern = (p as NSString).deletingLastPathComponent
            if eltern == "/Volumes" || eltern == p || eltern.isEmpty { return nil }
            p = eltern
            if dateisystem(p) == "autofs" { return nil }   // Freigabe ueber autofs nicht eingehaengt
        }
        let u = URL(fileURLWithPath: p)
        let keys: Set<URLResourceKey> = [.volumeURLKey, .volumeLocalizedNameKey, .volumeIsLocalKey, .volumeIsInternalKey,
                                         .volumeUUIDStringKey, .volumeURLForRemountingKey]
        guard let v = try? u.resourceValues(forKeys: keys), let wurzel = v.volume?.path else { return nil }
        let fs = dateisystem(p)
        if fs == "autofs" { return nil }
        let art: Art = v.volumeIsLocal == false ? .netz : v.volumeIsInternal == true ? .intern : .extern
        let kennung = v.volumeUUIDString ?? v.volumeURLForRemounting.map { ohneBenutzer($0) } ?? wurzel
        return Speicher(name: v.volumeLocalizedName ?? (wurzel as NSString).lastPathComponent, art: art, kennung: kennung,
                        wurzel: wurzel, dateisystem: fs)
    }

    /// Freigabe-Adresse ohne Benutzer/Passwort (smb://benutzer@host/freigabe -> smb://host/freigabe)
    static func ohneBenutzer(_ u: URL) -> String {
        guard var k = URLComponents(url: u, resolvingAgainstBaseURL: false) else { return u.absoluteString }
        k.user = nil; k.password = nil
        return (k.string ?? u.absoluteString).lowercased()
    }

    static func dateisystem(_ pfad: String) -> String {
        var s = statfs()
        guard statfs(pfad, &s) == 0 else { return "" }
        return withUnsafePointer(to: &s.f_fstypename) { $0.withMemoryRebound(to: CChar.self, capacity: 16) { String(cString: $0) } }
    }

    /// FAT32 (macOS-Name msdos): eine Datei hoechstens 4 GiB - 1 Byte
    public var fat32: Bool { dateisystem == "msdos" }
    public static let fat32Grenze: Int64 = 4_294_967_295

    /// Kommt das Laufwerk unter anderem Pfad zurueck (macOS haengt es bei einem Namenskonflikt z. B. als "T7 1" ein), findet
    /// es sich ueber die Kennung wieder. Liefert den heutigen Pfad zu `pfad` (oder nil). Im Hintergrund aufrufen.
    public func heutigerPfad(_ pfad: String) -> String? {
        guard pfad.hasPrefix(wurzel) else { return nil }
        let rest = String(pfad.dropFirst(wurzel.count))
        if FileManager.default.fileExists(atPath: wurzel), Speicher.von(wurzel)?.kennung == kennung { return pfad }
        let keys: [URLResourceKey] = [.volumeUUIDStringKey, .volumeURLForRemountingKey]
        for v in FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: []) ?? [] {
            guard let r = try? v.resourceValues(forKeys: Set(keys)) else { continue }
            let k = r.volumeUUIDString ?? r.volumeURLForRemounting.map { Speicher.ohneBenutzer($0) }
            if k == kennung { return v.path + rest }
        }
        return nil
    }
}

/// Gibt es den Pfad? Gewartet wird, solange macOS wartet (warteAuf, ohne eigene Zeitgrenze); nil = abgebrochen.
public enum Erreichbarkeit: String, Codable, Sendable {
    case ja, nein, haengt   // haengt: nur noch fuer gespeicherte Listen aus 1.3.0
    public static func pruefe(_ pfad: String, abbruch: Abbruch = Abbruch.aktuell) -> Erreichbarkeit? {
        warteAuf(abbruch) { FileManager.default.fileExists(atPath: pfad) ? Erreichbarkeit.ja : .nein }
    }
}

/// Eignung eines Zielordners (vor dem Start und vor dem Verschieben; im Hintergrund aufrufen)
public enum ZielProblem: Equatable, Sendable {
    case nichtErreichbar
    case schreibgeschuetzt
    case zuGrossFuerFat32                 // Film groesser als 4 GB, Ziel FAT32
    case voll(frei: Int64, braucht: Int64)

    /// `bytes`: Groesse des Films (geschaetzt bzw. echt); nil = Groesse unbekannt (nur Erreichbarkeit/Schreibschutz).
    /// Wartet, solange macOS wartet; Abbrechen beendet das Warten (Fehler "abgebrochen").
    public static func pruefe(ordner: String, bytes: Int64?, abbruch: Abbruch = Abbruch.aktuell) throws -> ZielProblem? {
        let r: ZielProblem?? = warteAuf(abbruch) { () -> ZielProblem? in
            guard FileManager.default.fileExists(atPath: ordner) else { return .nichtErreichbar }
            let schreibbar = FileManager.default.isWritableFile(atPath: ordner)
            let nurLesen = (try? URL(fileURLWithPath: ordner, isDirectory: true).resourceValues(forKeys: [.volumeIsReadOnlyKey]))?.volumeIsReadOnly == true
            if !schreibbar || nurLesen { return .schreibgeschuetzt }
            guard let b = bytes else { return nil }
            if Speicher.dateisystem(ordner) == "msdos" && b > Speicher.fat32Grenze { return .zuGrossFuerFat32 }
            if let frei = Platz.freiLautMacOS(ordner), frei < b + 200_000_000 {   // etwas Luft fuer das Dateisystem
                return .voll(frei: frei, braucht: b)
            }
            return nil
        }
        guard let ergebnis = r else { throw VTFehler("abgebrochen", art: .abgebrochen) }
        return ergebnis
    }
}
