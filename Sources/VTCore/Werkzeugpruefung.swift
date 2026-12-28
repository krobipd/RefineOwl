// Werkzeuge pruefen und fehlende per Homebrew installieren.
// vtenc steckt fertig gebaut im App-Paket.
import Foundation
import VideoToolbox

public struct WerkzeugStatus {
    public let name: String
    public let formel: String
    public let vorhanden: Bool
    public init(name: String, formel: String, vorhanden: Bool) { self.name = name; self.formel = formel; self.vorhanden = vorhanden }
}

let FORMELN: [(String, String)] = [("ffmpeg", "ffmpeg"), ("ffprobe", "ffmpeg"), ("mkvmerge", "mkvtoolnix"), ("mkvextract", "mkvtoolnix"), ("dovi_tool", "dovi_tool"),
                                   ("hdr10plus_tool", "hdr10plus_tool")]
let BREW_PFADE = ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"]

public func findeBrew() -> String? {
    Werkzeuge.finde("brew") ?? BREW_PFADE.first { FileManager.default.isExecutableFile(atPath: $0) }
}

/// Kann dieser Mac Apples Rauschfilter? (Testschalter OHNE_FILTER=1: nein). Sonst wird ohne Entrauschen kodiert.
public let filterMoeglich = Testschalter.wert("OHNE_FILTER") != "1" && VTTemporalNoiseFilterConfiguration.isSupported

public func macOSHauptversion() -> Int { ProcessInfo.processInfo.operatingSystemVersion.majorVersion }

/// Stand der Werkzeuge. VT_TEST_FEHLT=ffmpeg,... tut fuer Tests so, als fehle etwas.
public func pruefeWerkzeuge() -> [WerkzeugStatus] {
    let test = Set((Testschalter.wert("FEHLT") ?? "").split(separator: ",").map(String.init))
    return FORMELN.map { WerkzeugStatus(name: $0.0, formel: $0.1, vorhanden: !test.contains($0.0) && Werkzeuge.finde($0.0) != nil) }
}

/// Homebrew-Formeln der fehlenden Werkzeuge
public func fehlendeFormeln() -> [String] { Set(pruefeWerkzeuge().filter { !$0.vorhanden }.map { $0.formel }).sorted() }

/// "brew install <formeln>", noch nicht gestartet; der Ordner von brew kommt in den Suchpfad (dort liegen danach die Werkzeuge)
public func brewInstall(_ brew: String, _ formeln: [String]) throws -> Process {
    Werkzeuge.suchpfadErgaenzen(brew)
    let p = try Process.programm([brew, "install"] + formeln)
    p.environment?["HOMEBREW_NO_ENV_HINTS"] = "1"
    return p
}

/// Werkzeuge, die da sind, aber nicht starten (z. B. fehlende Bibliothek nach einer halben Installation)
public func werkzeugeOhneStart() throws -> [String] {
    try FORMELN.map { $0.0 }.filter { n in
        try Abbruch.aktuell.pruefe()
        return (try? lauf([n, n.hasPrefix("ff") ? "-version" : "--version"], pruefen: false))?.status != 0
    }
}

/// Kommandozeile: fehlende Formeln per brew install. Homebrew selbst muss da sein
/// (die App bietet dafuer den offiziellen Installer an, Stufe 2).
public func sicherstellenWerkzeuge(_ log: (String) -> Void) throws {
    let fehlt = fehlendeFormeln()
    if fehlt.isEmpty { return }
    guard let brew = findeBrew() else {
        throw VTFehler("Homebrew fehlt - offiziellen Installer von https://brew.sh ausfuehren oder die App benutzen", art: .werkzeug)
    }
    log("Installiere fehlende Werkzeuge per Homebrew: \(fehlt.joined(separator: " ")) ...")
    let p = try brewInstall(brew, fehlt)
    try p.run(); p.waitUntilExit()
    let noch = FORMELN.map { $0.0 }.filter { Werkzeuge.finde($0) == nil }
    if p.terminationStatus != 0 || !noch.isEmpty {
        throw VTFehler("Installation unvollstaendig (fehlt noch: \(noch.isEmpty ? "siehe Homebrew-Meldung" : noch.joined(separator: " ")))",
                       anzeige: "Installation unvollständig (es fehlt noch: \(noch.joined(separator: ", ")))", art: .werkzeug)
    }
    log("    Werkzeuge vorhanden")
}
