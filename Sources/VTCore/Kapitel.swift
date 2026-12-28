// Kapitel einer MKV: nur die Standard-Fassung, und die Liste fuer die Pruefung.
import Foundation

/// Kapitel einer MKV-Quelle als XML sichern, nur die Standard-Fassung (Edition): die mit EditionFlagDefault 1, sonst die erste
/// (Matroska-Regel). Eine Quelle mit einer Fassung wird 1:1 uebernommen.
func standardKapitelSichern(_ quelle: String, _ ziel: String, _ alle: String) throws {
    try lauf(["mkvextract", quelle, "chapters", alle], speicher: true)
    let doc = try XMLDocument(contentsOf: URL(fileURLWithPath: alle))
    guard let wurzel = doc.rootElement() else { throw VTFehler("Kapitel der Quelle nicht lesbar", art: .programm, programm: "mkvextract") }
    let fassungen = wurzel.elements(forName: "EditionEntry")
    let standard = fassungen.first { $0.elements(forName: "EditionFlagDefault").first?.stringValue == "1" } ?? fassungen.first
    // Testschalter VT_TEST_KAPITEL_ALLE=1: alle Fassungen behalten - die Pruefung muss anschlagen
    if Testschalter.wert("KAPITEL_ALLE") != "1" { for f in fassungen where f !== standard { f.detach() } }
    try doc.xmlData(options: .nodePrettyPrint).write(to: URL(fileURLWithPath: ziel))
    try? FileManager.default.removeItem(atPath: alle)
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
