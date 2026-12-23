// Tempo-Liste (seit 1.6.0): Abschnittszahl je Chip fuer alle Macs, chips.json im GitHub-Projekt. Ein Chip ist ueberall gleich
// schnell, deshalb misst nur der erste Mac mit einem neuen Chip. Gilt nur ohne eigene Messung (Tempospeicher.geltend()).
// Die App laedt die Liste beim Start und merkt sich die letzte Fassung; ohne Netz gilt die gemerkte, ohne gemerkte misst der
// Mac selbst. Beim Kodieren wartet nichts auf das Netz.
import Foundation

public struct TempoListe: Codable, Sendable {
    public struct Eintrag: Codable, Sendable { public var sections: Int }   // weitere Felder (fps, macos, picture) braucht die App nicht
    var format: Int
    var chips: [String: Eintrag]

    static let projekt = "https://github.com/krobipd/RefineOwl"
    static let adresse = URL(string: "https://raw.githubusercontent.com/krobipd/RefineOwl/main/chips.json")!
    static var datei: URL { Ablage.daten.appendingPathComponent("chips.json", isDirectory: false) }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var zwischen: TempoListe??   // die Oberflaeche fragt mehrmals je Sekunde

    /// lesbar, bekanntes Format und nur Abschnittszahlen, mit denen die App auch selbst misst
    static func pruefe(_ d: Data) -> TempoListe? {
        guard let l = try? JSONDecoder().decode(TempoListe.self, from: d), l.format == 1,
              l.chips.values.allSatisfy({ (1...8).contains($0.sections) }) else { return nil }
        return l
    }

    static var gemerkt: TempoListe? {
        lock.lock(); defer { lock.unlock() }
        if let z = zwischen { return z }
        let l = (try? Data(contentsOf: datei)).flatMap(pruefe)
        zwischen = .some(l)
        return l
    }

    public static func eintrag(_ chip: String) -> Eintrag? { gemerkt?.chips[chip] }

    /// neue Fassung merken; eine unlesbare Antwort aendert nichts
    @discardableResult
    public static func merken(_ d: Data) -> Bool {
        guard let l = pruefe(d) else { return false }
        try? FileManager.default.createDirectory(at: datei.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? d.write(to: datei, options: .atomic)
        lock.lock(); zwischen = .some(l); lock.unlock()
        return true
    }

    /// Beim Start der App. Kein Netz oder GitHub nicht erreichbar: still, die gemerkte Fassung gilt weiter
    public static func laden() async {
        let s = URLSession(configuration: .ephemeral)
        defer { s.finishTasksAndInvalidate() }
        guard let (d, a) = try? await s.data(from: adresse), (a as? HTTPURLResponse)?.statusCode == 200 else { return }
        merken(d)
    }

    // --- neuer Chip: Messwert ueber ein ausgefuelltes GitHub-Issue melden (.github/workflows/chips.yml traegt ihn ein) ---------

    /// Eigene Messung eines Chips, den die Liste noch nicht kennt. nil ohne geladene Liste und bei virtuellen Maschinen
    public static func meldbar(_ m: TempoMessung? = Tempospeicher.lesen()) -> TempoMessung? {
        guard let m = m, let l = gemerkt, l.chips[m.chip] == nil, ["1", "2", "3", "4"].allSatisfy({ m.fps[$0] != nil }),
              m.chip.wholeMatch(of: #/Apple M[1-9][0-9]?( (Pro|Max|Ultra))?/#) != nil else { return nil }
        return m
    }

    /// Seite "neues Issue" mit ausgefuelltem Titel und Text; abgeschickt wird erst dort
    public static func meldeAdresse(_ m: TempoMessung) -> URL {
        struct Bericht: Encodable { var chip: String; var macos: Int; var picture: String?; var fps: [String: Double] }
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        let b = Bericht(chip: m.chip, macos: m.macos, picture: m.bild, fps: m.fps.mapValues { ($0 * 10).rounded() / 10 })
        let json = (try? enc.encode(b)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        var u = URLComponents(string: projekt + "/issues/new")!
        u.queryItems = [URLQueryItem(name: "title", value: "Chip: \(m.chip)"),
                        URLQueryItem(name: "body", value: "Speed of a new chip, measured by RefineOwl. Just submit this issue, the list is updated automatically.\n\n```json\n\(json)\n```\n")]
        return u.url!
    }
}
