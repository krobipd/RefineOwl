// Kapitel einer MKV: nur die Standard-Fassung, und die Liste fuer die Pruefung.
import Foundation

/// Kapitel einer MKV-Quelle als XML sichern, nur die Standard-Fassung (Edition): die mit EditionFlagDefault 1, sonst die erste
/// (Matroska-Regel). Eine Quelle mit einer Fassung wird 1:1 uebernommen. `vorlauf`: so viel ruecken die Zeiten nach vorn (Fakten.vorlauf).
func standardKapitelSichern(_ quelle: String, _ ziel: String, _ alle: String, vorlauf: Double = 0) throws {
    try lauf(["mkvextract", quelle, "chapters", alle], speicher: true)
    let doc = try XMLDocument(contentsOf: URL(fileURLWithPath: alle))
    guard let wurzel = doc.rootElement() else { throw VTFehler("Kapitel der Quelle nicht lesbar", art: .programm, programm: "mkvextract") }
    let fassungen = wurzel.elements(forName: "EditionEntry")
    let standard = fassungen.first { $0.elements(forName: "EditionFlagDefault").first?.stringValue == "1" } ?? fassungen.first
    // Testschalter VT_TEST_KAPITEL_ALLE=1: alle Fassungen behalten - die Pruefung muss anschlagen
    if Testschalter.wert("KAPITEL_ALLE") != "1" { for f in fassungen where f !== standard { f.detach() } }
    if vorlauf > 0 {
        for case let z as XMLElement in try doc.nodes(forXPath: "//ChapterTimeStart | //ChapterTimeEnd") {
            guard let alt = z.stringValue, let neu = kapitelzeit(alt, minus: vorlauf) else { throw VTFehler("Kapitelzeit nicht lesbar: \(z.stringValue ?? "")", art: .intern) }
            z.stringValue = neu
        }
    }
    try doc.xmlData(options: .nodePrettyPrint).write(to: URL(fileURLWithPath: ziel))
    try? FileManager.default.removeItem(atPath: alle)
}

/// Kapitelzeit "HH:MM:SS.nnnnnnnnn" um `minus` Sekunden frueher, nie vor 0; gerechnet in ganzen Nanosekunden
func kapitelzeit(_ text: String, minus: Double) -> String? {
    let teile = text.split(separator: ":")
    guard teile.count == 3, let h = Int(teile[0]), let m = Int(teile[1]) else { return nil }
    let s = teile[2].split(separator: ".")
    guard (1...2).contains(s.count), let ganze = Int(s[0]), let bruch = Int((s.count == 2 ? String(s[1]) : "").padding(toLength: 9, withPad: "0", startingAt: 0)) else { return nil }
    let ns = max(0, ((h * 60 + m) * 60 + ganze) * 1_000_000_000 + bruch - Int((minus * 1e9).rounded()))
    let sek = ns / 1_000_000_000
    return String(format: "%02d:%02d:%02d.%09d", sek / 3600, sek / 60 % 60, sek % 60, ns % 1_000_000_000)
}

/// Zahl der Fassungen und je Kapitel "Anfang Name" (auch Unterkapitel) einer mkvextract-Kapiteldatei - fuer die Pruefung
func kapitelListe(_ pfad: String) throws -> (fassungen: Int, kapitel: [String]) {
    let doc = try XMLDocument(contentsOf: URL(fileURLWithPath: pfad))
    let fassungen = doc.rootElement()?.elements(forName: "EditionEntry") ?? []
    let kapitel = try doc.nodes(forXPath: "//ChapterAtom").compactMap { $0 as? XMLElement }.map { a in
        (a.elements(forName: "ChapterTimeStart").first?.stringValue ?? "") + " "
            + (a.elements(forName: "ChapterDisplay").first?.elements(forName: "ChapterString").first?.stringValue ?? "")
    }
    return (fassungen.count, kapitel)
}
