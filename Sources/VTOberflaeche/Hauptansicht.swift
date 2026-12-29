// Fenster der App (SwiftUI, macOS 26+): ein Fenster, das je nach Zustand umschaltet.
import SwiftUI
import AppKit
import VTCore

/// Fensterinhalt ohne Werkzeugleiste (vtvorschau rendert ihn direkt; die Werkzeugleiste braucht ein echtes Fenster)
public struct Hauptinhalt: View {
    @Bindable var m: AppModell
    public init(modell: AppModell) { m = modell }
    public var body: some View {
        Group {
            switch m.zustand {
            case .pruefe: ProgressView("Werkzeuge werden geprüft …").frame(width: 520, height: 260)
            case .fehlt, .installiere: WerkzeugAnsicht(m: m)
            case .bereit: LeerAnsicht(m: m)
            case .analysiere: AnalyseLaeuft(m: m)
            case .auswahl: AuswahlAnsicht(m: m)
            case .kodiere: StatusAnsicht(m: m)
            case .fertig: FertigAnsicht(m: m)
            case .fehler: FehlerAnsicht(m: m)
            }
        }
        // Klick auf einen Film mit Problem: ganze Meldung mit Knoepfen
        .sheet(isPresented: Binding(get: { m.problemBlattEintrag != nil }, set: { if !$0 { m.problemBlattID = nil } })) {
            if let e = m.problemBlattEintrag { ProblemBlatt(e: e, m: m) }
        }
        .alert(m.entfernenFrageEintrag.map { String(localized: "„\($0.name)“ aus der Liste nehmen? Der Zwischenstand wird gelöscht.") } ?? "",
               isPresented: Binding(get: { m.entfernenFrageEintrag != nil }, set: { if !$0 { m.entfernenFrageID = nil } })) {
            Button("Aus der Liste nehmen", role: .destructive) { if let e = m.entfernenFrageEintrag { m.entfernen(e) }; m.entfernenFrageID = nil }
            Button(abbrechenKnopf, role: .cancel) { m.entfernenFrageID = nil }
        }
        .alert("Das hat nicht geklappt", isPresented: Binding(get: { m.meldung != nil }, set: { if !$0 { m.meldung = nil } })) {
            Button("OK", role: .cancel) { m.meldung = nil }
        } message: { Text(m.meldung ?? "") }
        .alert("Dein Mac hat einen neuen Chip", isPresented: Binding(get: { m.chipFrage != nil }, set: { if !$0 { m.chipFrage = nil } }), presenting: m.chipFrage) { c in
            Button("Auf GitHub teilen …") { m.chipMelden(c) }
            Button("Nicht teilen", role: .cancel) {}
        } message: { c in ChipFrageText(chip: c.chip) }
    }
}

/// Text der Frage "Messwert teilen?"
public struct ChipFrageText: View {
    let chip: String
    public init(chip: String) { self.chip = chip }
    public var body: some View {
        Text("RefineOwl kennt den \(chip) noch nicht und hat sein Tempo gemessen. Teilst du den Wert, müssen andere Macs mit diesem Chip nicht mehr messen.\n\nEs öffnet sich eine ausgefüllte Seite auf GitHub mit Chip, macOS-Version, Bildgröße und Tempo. Zum Abschicken brauchst du ein GitHub-Konto, der Eintrag ist öffentlich.")
    }
}

public struct Hauptansicht: View {
    @Bindable var m: AppModell
    public init(modell: AppModell) { m = modell }

    public var body: some View {
        Hauptinhalt(modell: m)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { m.quelleWaehlen() } label: {
                    Label(m.liste.isEmpty ? String(localized: "Quelle wählen …") : String(localized: "Filme hinzufügen …"), systemImage: "film")
                }
                    .disabled(!m.kannHinzufuegen)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in   // ein oder mehrere Filme / Ordner
            guard !urls.isEmpty, m.kannHinzufuegen else { return false }
            m.hinzufuegen(urls); return true
        }
        .navigationTitle(m.istListe ? String(localized: "RefineOwl · \(m.liste.count) Filme")
                         : m.zustand == .kodiere || m.zustand == .auswahl ? (m.quelle?.lastPathComponent ?? "RefineOwl") : "RefineOwl")
    }
}
