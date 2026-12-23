// Einstellungen im macOS-Einstellungsfenster (App-Menue "Einstellungen ..." bzw. Cmd-Komma): Allgemein, Presets, Speicher.
import SwiftUI
import AppKit
import VTCore

public enum EinstellungsReiter: Hashable { case allgemein, presets, speicher }

public struct EinstellungenAnsicht: View {
    @Bindable var m: AppModell
    public init(modell: AppModell) { m = modell }
    public var body: some View {
        TabView(selection: $m.reiter) {
            Tab("Allgemein", systemImage: "gearshape", value: EinstellungsReiter.allgemein) { AllgemeinReiter(m: m) }
            Tab("Presets", systemImage: "slider.horizontal.3", value: EinstellungsReiter.presets) { PresetReiter(m: m) }
            Tab(String(localized: "einstellungen.speicher", defaultValue: "Speicher", comment: "Reiter der Einstellungen: Speicherplatz (Storage)"), systemImage: "internaldrive", value: EinstellungsReiter.speicher) { SpeicherReiter(m: m) }
        }
        .frame(width: 720)
        .alert("Das hat nicht geklappt", isPresented: Binding(get: { m.einstellungsMeldung != nil }, set: { if !$0 { m.einstellungsMeldung = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(m.einstellungsMeldung ?? "") }
    }
}

// --- Allgemein ----------------------------------------------------------------------------------------------------

public struct AllgemeinReiter: View {
    @Bindable var m: AppModell
    @State var zusatz: String
    @FocusState var zusatzAktiv: Bool
    public init(m: AppModell) { self.m = m; _zusatz = State(initialValue: m.werte.zusatz) }
    static func name(_ code: String) -> String { sprachName(code) }
    static let kofi = URL(string: "https://ko-fi.com/krobipd")!, paypal = URL(string: "https://paypal.me/krobipd")!
    public var body: some View {
        Form {
            Section {
                ForEach(Array(m.werte.sprachen.enumerated()), id: \.element) { i, c in
                    HStack {
                        Text(verbatim: "\(i + 1).").foregroundStyle(.secondary).monospacedDigit()
                        Text(Self.name(c))
                        Spacer()
                        if i > 0 {
                            Button { m.werte.sprachen.swapAt(i, i - 1) } label: { Image(systemName: "arrow.up") }
                                .buttonStyle(.borderless).help("Nach oben").accessibilityLabel(Text("Nach oben"))
                        }
                        if m.werte.sprachen.count > 1 {
                            Button { m.werte.sprachen.removeAll { $0 == c } } label: { Image(systemName: "minus.circle") }
                                .buttonStyle(.borderless).help("Entfernen").accessibilityLabel(Text("Entfernen"))
                        }
                    }
                }
                Menu("Sprache hinzufügen") {
                    ForEach(Einstellwerte.auswahl.filter { !m.werte.sprachen.contains($0) }.map { ($0, Self.name($0)) }
                        .sorted { $0.1.localizedStandardCompare($1.1) == .orderedAscending }, id: \.0) { c, n in Button(n) { m.werte.sprachen.append(c) } }
                }
                .fixedSize()
                Picker("Ist keine davon im Film", selection: $m.werte.sonstStandard) {
                    Text("Film ablehnen").tag(false)
                    Text("Standard-Tonspur nehmen").tag(true)
                }
            } header: { Text("Sprachen") } footer: {
                Text("Die App nimmt den Ton in der obersten Sprache, die der Film hat. Untertitel richten sich nach denselben Sprachen.")
            }
            Section {
                TextField("Zusatz", text: $zusatz).focused($zusatzAktiv).onSubmit { zusatzSichern() }
                    .onChange(of: zusatzAktiv) { _, an in if !an { zusatzSichern() } }
                LabeledContent("Beispiel", value: "Film" + Einstellwerte.bereinigt(zusatz) + ".mkv")
            } header: { Text("Dateiname") } footer: {
                Text("Am Zusatz erkennt die App fertige Filme und lässt sie aus, wenn du einen ganzen Ordner hinzufügst.")
            }
            Section {
                Toggle(isOn: $m.werte.quelleInPapierkorb) {
                    Text("Danach in den Papierkorb legen")
                    Text("Erst wenn alle Prüfungen bestanden sind und der fertige Film am Ziel liegt. Endgültig gelöscht wird nie etwas.")
                }
            } header: { Text("Quelle") } footer: {
                Text("Laufwerke ohne Papierkorb, oft Netzlaufwerke: Die Quelle bleibt liegen.")
            }
            Section {
                Toggle("Updates automatisch installieren", isOn: Bindable(m.updates).automatisch)
                HStack {
                    if let g = m.updates.geladen { Text("Version \(g) wird beim Beenden installiert").font(.callout).foregroundStyle(.secondary) }
                    Spacer()
                    Button("Nach Updates suchen …") { m.updates.suchen?() }
                }
            } header: { Text("Updates") } footer: {
                Text("Die App sucht einmal am Tag auf GitHub, aber nie, während sie kodiert. Installiert wird beim Beenden.")
            }
            Section {
                HStack {
                    Text("RefineOwl ist kostenlos. Wenn du die Entwicklung unterstützen möchtest, freue ich mich über einen Kaffee.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button { NSWorkspace.shared.open(Self.kofi) } label: { Text(verbatim: "Ko-fi") }
                    Button { NSWorkspace.shared.open(Self.paypal) } label: { Text(verbatim: "PayPal") }
                }
            } header: { Text("Unterstützen") }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
        .onDisappear { zusatzSichern() }
    }
    func zusatzSichern() { m.zusatzSetzen(zusatz); zusatz = m.werte.zusatz }
}

// --- Presets ------------------------------------------------------------------------------------------------------

public struct PresetReiter: View {
    @Bindable var m: AppModell
    public init(m: AppModell) { self.m = m }
    var preset: Preset { m.presets.first { $0.id == m.bearbeitetesPreset } ?? m.presets[0] }
    public var body: some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                List(selection: Binding(get: { preset.id }, set: { if let id = $0 { m.bearbeitetesPreset = id } })) {
                    ForEach(Aufloesung.allCases, id: \.self) { a in
                        let l = m.presets(a)
                        if !l.isEmpty {
                            Section(a.name) {
                                ForEach(l) { p in
                                    HStack(spacing: 6) {
                                        Text(p.name).lineLimit(1).truncationMode(.middle)
                                        if p.fest { Spacer(minLength: 4); Image(systemName: "lock.fill").font(.caption).foregroundStyle(.secondary).accessibilityHidden(true) }
                                    }
                                    .tag(p.id)
                                }
                            }
                        }
                    }
                }
                .listStyle(.sidebar)
                Divider()
                HStack(spacing: 8) {
                    Button("Duplizieren") { m.bearbeitetesPreset = m.presetDuplizieren(preset).id }
                    Spacer(minLength: 0)
                    Button { let id = preset.id; m.bearbeitetesPreset = nil; m.presetLoeschen(id) } label: { Image(systemName: "trash") }
                        .disabled(preset.fest).help("Löschen").accessibilityLabel(Text("Löschen"))
                }
                .padding(10)
            }
            .frame(width: 220)
            Divider()
            PresetFormular(m: m, preset: preset).id(preset.id)
        }
        .frame(height: 560)
    }
}

public struct PresetFormular: View {
    @Bindable var m: AppModell
    @State var p: Preset
    @State var name: String
    @FocusState var nameAktiv: Bool
    public init(m: AppModell, preset: Preset) { self.m = m; _p = State(initialValue: preset); _name = State(initialValue: preset.name) }
    public var body: some View {
        Form {
            Section {
                TextField("Name", text: $name).focused($nameAktiv).onSubmit { nameSichern() }
                    .onChange(of: nameAktiv) { _, an in if !an { nameSichern() } }
                Picker("Auflösung", selection: $p.aufloesung) { ForEach(Aufloesung.allCases, id: \.self) { Text($0.beschreibung).tag($0) } }
            } footer: {
                if p.fest { Text("Dieses Preset ist fest eingebaut. Zum Anpassen duplizieren.") }
            }
            Section {
                LabeledContent("Qualität") {
                    HStack {
                        Slider(value: Binding(get: { Double(p.qualitaet) }, set: { p.qualitaet = Int($0.rounded()) }),
                               in: Double(Preset.qualitaetBereich.lowerBound)...Double(Preset.qualitaetBereich.upperBound)).labelsHidden()
                        Text(verbatim: "\(p.qualitaet)").monospacedDigit().frame(width: 30, alignment: .trailing)
                    }
                }
                Picker("Entrauschen", selection: $p.stufe) { ForEach(Stufe.allCases, id: \.self) { Text(stufeName($0)).tag($0) } }
                if p.stufe == .eigene {
                    LabeledContent("Stärke") {
                        HStack {
                            Slider(value: Binding(get: { p.eigeneStaerke }, set: { p.eigeneStaerke = ($0 * 20).rounded() / 20 }), in: Preset.staerkeBereich).labelsHidden()
                            Text(komma(p.eigeneStaerke)).monospacedDigit().frame(width: 40, alignment: .trailing)
                        }
                    }
                }
                Toggle("Schwarze Balken entfernen", isOn: $p.balkenWeg)
                Toggle("Dolby Vision hinzufügen", isOn: $p.dvHinzu)
            } header: { Text(String(localized: "preset.bild", defaultValue: "Bild", comment: "Preset: Abschnitt fuer das Bild (Qualitaet, Entrauschen, Balken)")) } footer: { Text("Mehr Qualität heißt größere Dateien. Dolby Vision geht nur bei Filmen mit HDR10.") }
            Section("Ton und Untertitel") {
                Picker("Ton", selection: $p.ton) { ForEach(TonWahl.allCases, id: \.self) { Text($0.name).tag($0) } }
                Picker("Untertitel", selection: $p.untertitel) { ForEach(UntertitelWahl.allCases, id: \.self) { Text($0.name).tag($0) } }
            }
        }
        .formStyle(.grouped)
        .disabled(p.fest)
        .onChange(of: p) { _, neu in m.presetSichern(neu) }
        .onDisappear { nameSichern() }
    }
    /// leerer oder schon vergebener Name: der bisherige kommt zurueck
    func nameSichern() {
        guard !p.fest, name != p.name else { return }
        var n = p; n.name = name
        m.presetSichern(n)
        guard let s = m.presets.first(where: { $0.id == p.id }) else { return }
        p = s; name = s.name
    }
}

// --- Speicher -----------------------------------------------------------------------------------------------------

public struct SpeicherReiter: View {
    @Bindable var m: AppModell
    @State var protokolle = Protokollstand()
    @State var nichtVerschoben = 0
    @State var tempo: TempoWert?
    @State var loeschenFrage = false
    @State var fehler: String?        // Loeschen/Neu messen gescheitert
    public init(m: AppModell) { self.m = m }

    public var body: some View {
        Form {
            Section {
                LabeledContent("Ordner", value: m.werte.zwischenordner ?? String(localized: "auf dem Mac"))
                HStack {
                    Spacer()
                    if m.werte.zwischenordner != nil { Button("Auf dem Mac speichern") { m.zwischenordnerSetzen(nil) } }
                    Button("Ändern …") { m.zwischenordnerWaehlen() }
                }
                .disabled(m.zustand == .kodiere)
            } header: { Text("Zwischendateien") } footer: {
                Text("Beim Kodieren braucht ein Film hier bis zu doppelt so viel Platz wie die Quelle. Danach löscht die App diese Dateien wieder.")
            }
            Section("Protokolle") {
                LabeledContent("Gespeichert", value: protokolle.anzahl == 0 ? String(localized: "protokolle.keine", defaultValue: "keine", comment: "Protokolle: keine")
                               : punktZeile([String(localized: "\(protokolle.anzahl) Protokolle"), ByteCountFormatter.string(fromByteCount: protokolle.bytes, countStyle: .file)]))
                HStack {
                    Button("Im Finder zeigen") { oeffnen(Protokollstand.ordner) }
                    Spacer()
                    Button("Ältere als 30 Tage löschen …") { loeschenFrage = true }
                        .disabled(protokolle.alt.isEmpty)
                }
            }
            Section("Nicht verschobene Filme") {
                LabeledContent("Im Filme-Ordner", value: nichtVerschoben == 0 ? String(localized: "filme.keine", defaultValue: "keine", comment: "nicht verschobene Filme: keine") : String(localized: "\(nichtVerschoben) Filme"))
                HStack {
                    Text("Fertige Filme, die nicht in den Zielordner verschoben werden konnten").font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button("Im Finder zeigen") { oeffnen(Platz.nichtVerschoben) }.disabled(nichtVerschoben == 0)
                }
            }
            Section("Tempo dieses Macs") {
                LabeledContent("Gleichzeitige Abschnitte", value: tempoText)
                HStack {
                    Text("Der nächste Film misst es einmal neu, etwa 2 Minuten").font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    if let c = TempoListe.meldbar() { Button("Messwert teilen …") { m.chipMelden(c) } }
                    Button("Neu messen") {
                        do { try Tempospeicher.vergessen() }
                        catch { fehler = String(localized: "Die gemerkte Messung ließ sich nicht löschen: \(error.localizedDescription)") }
                        aktualisieren()
                    }
                        .disabled(tempo == nil || m.zustand == .kodiere)
                }
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { aktualisieren() }
        .confirmationDialog(String(localized: "\(protokolle.alt.count) Protokolle löschen?"),
                            isPresented: $loeschenFrage) {
            Button("Löschen", role: .destructive) {
                var nicht: [String] = []
                for p in protokolle.alt {
                    do { try FileManager.default.removeItem(atPath: p) } catch { nicht.append((p as NSString).lastPathComponent) }
                }
                if !nicht.isEmpty { fehler = String(localized: "\(nicht.count) Protokolle ließen sich nicht löschen: \(nicht.prefix(3).joined(separator: ", "))") }
                aktualisieren()
            }
            Button("Behalten", role: .cancel) {}
        } message: { Text("Alle Protokolle, die älter als 30 Tage sind. Protokolle laufender Filme bleiben.") }
        .alert("Das hat nicht geklappt", isPresented: Binding(get: { fehler != nil }, set: { if !$0 { fehler = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(fehler ?? "") }
    }

    var tempoText: String {
        guard let t = tempo else { return String(localized: "noch nicht gemessen") }
        if case .gemessenAm(let d) = t.herkunft {
            return punktZeile(["\(t.abschnitte)", String(localized: "gemessen am \(d.formatted(date: .numeric, time: .omitted))")])
        }
        return punktZeile(["\(t.abschnitte)", String(localized: "bekannter Wert für \(Tempospeicher.chip)")])
    }

    func aktualisieren() {
        protokolle = Protokollstand.lesen(laufend: m.laufendeProtokolle)
        nichtVerschoben = ((try? FileManager.default.contentsOfDirectory(atPath: Platz.nichtVerschoben)) ?? []).filter { $0.hasSuffix(".mkv") }.count
        tempo = Tempospeicher.geltend()
    }

    func oeffnen(_ ordner: String) {
        try? FileManager.default.createDirectory(atPath: ordner, withIntermediateDirectories: true)
        NSWorkspace.shared.open(URL(fileURLWithPath: ordner))
    }
}

/// Protokolle in ~/Library/Logs/RefineOwl (macOS-Ort fuer Protokolle; der Finder blendet ~/Library aus)
public struct Protokollstand {
    public var anzahl = 0
    public var bytes: Int64 = 0
    public var alt: [String] = []      // aelter als 30 Tage und nicht von einem laufenden Film
    public init() {}
    public static var ordner: String { Ablage.protokolle.path }

    static func lesen(laufend: Set<String>) -> Protokollstand {
        var s = Protokollstand()
        let grenze = Date().addingTimeInterval(-30 * 86400)
        for n in (try? FileManager.default.contentsOfDirectory(atPath: ordner)) ?? [] where n.hasSuffix(".log") {
            let p = (ordner as NSString).appendingPathComponent(n)
            let a = try? FileManager.default.attributesOfItem(atPath: p)
            s.anzahl += 1
            s.bytes += (a?[.size] as? NSNumber)?.int64Value ?? 0
            if let d = a?[.modificationDate] as? Date, d < grenze, !laufend.contains(p) { s.alt.append(p) }
        }
        return s
    }
}

extension AppModell {
    /// Protokolle von Filmen, die gerade bearbeitet werden (nie loeschen)
    public var laufendeProtokolle: Set<String> {
        Set(liste.filter { $0.stand.laeuft || $0.stand == .vorbereitet || $0.stand == .kodiert }.compactMap { $0.protokollPfad })
    }
}
