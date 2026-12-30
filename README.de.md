<div align="center">

<img src="Symbol/RefineOwl.svg" width="160" alt="Symbol von RefineOwl">

# RefineOwl

**Macht Filme auf Apple-Chips kleiner und sauberer: entrauschen, Balken entfernen, Dolby Vision behalten oder erzeugen, als HEVC kodieren**

**Release:** [![Release](https://img.shields.io/github/v/release/krobipd/RefineOwl?sort=semver&label=Release&color=2ea44f)](https://github.com/krobipd/RefineOwl/releases/latest) [![Downloads](https://img.shields.io/github/downloads/krobipd/RefineOwl/RefineOwl.zip?label=Downloads&displayAssetName=false&color=2ea44f)](https://github.com/krobipd/RefineOwl/releases)

**Build:** [![Build](https://github.com/krobipd/RefineOwl/actions/workflows/build.yml/badge.svg)](https://github.com/krobipd/RefineOwl/actions/workflows/build.yml) ![macOS 26+](https://img.shields.io/badge/macOS-26%2B-000000?logo=apple&logoColor=white) ![Apple silicon](https://img.shields.io/badge/Apple%20silicon-only-555555) [![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

**Support:** [![Ko-fi](https://img.shields.io/badge/Ko--fi-Support-ff5e5b?logo=ko-fi)](https://ko-fi.com/krobipd) [![PayPal](https://img.shields.io/badge/Donate-PayPal-blue.svg)](https://paypal.me/krobipd)

[English description](README.md)

</div>

---

RefineOwl ist eine native Mac-App, die Filme mit Apples eigener Hardware neu kodiert: Die Media Engine dekodiert und
kodiert, dazwischen entfernt Apples Rauschfilter Körnung und Rauschen. Einen Film oder einen ganzen Ordner
hineinziehen, **Alle starten** drücken, fertige Dateien abholen.

![Hauptfenster](docs/img/main-window.png)

## Was die App kann

- **Entrauschen in Hardware** mit Apples Rauschfilter. *Auto* misst das Rauschen jedes Films an 20 Stellen und wählt
  die Stärke; Leicht, Mittel, Stark oder eine eigene Stärke sind einen Klick entfernt.
- **Dolby Vision und HDR10+ bleiben erhalten.** Hat ein Film nur HDR10, kann RefineOwl Dolby Vision (Profil 8.1)
  erzeugen, aus vorhandenen HDR10+-Daten und aus einer eigenen Helligkeitsmessung. Reine HDR10-Filme werden dabei
  Szene für Szene angepasst: dunkle etwas heller, gleißende Flächen ruhiger, flache mit mehr Lichtern.
- **Schwarze Balken** werden erkannt und vor dem Kodieren entfernt.
- **Ton wird nie neu kodiert.** Die beste Spur in deinen Sprachen wird unverändert übernommen, auf Wunsch dazu eine
  5.1-Spur. Erzwungene Untertitel und Kapitel kommen mit.
- **Presets je Auflösung.** 4K, Full HD, 720p und SD haben eigene Einstellungen, die App ordnet jeden Film selbst zu.
- **Eine echte Warteliste.** Während ein Film kodiert, wird der nächste schon eingelesen. Die Liste übersteht einen Neustart. Jeder Film lässt sich jederzeit herausnehmen, die anderen laufen weiter.
- **Geprüfte Ergebnisse.** Bildzahl, HDR-Werte, Tonversatz und Spuren werden geprüft, bevor der Film an sein Ziel
  kommt. Scheitert ein Schritt, sagt die App warum und macht wo möglich genau dort weiter.
- **37 Sprachen**, passend zur Systemsprache.

## Voraussetzungen

- Mac mit Apple-Chip und **macOS 26** oder neuer
- ffmpeg, MKVToolNix, dovi_tool und hdr10plus_tool. Fehlt etwas, installiert es die App über
  [Homebrew](https://brew.sh), auch Homebrew selbst.
- Freier Platz für Zwischendateien: bis zum Doppelten der Filmgröße. In den Einstellungen lässt sich ein anderes
  Laufwerk wählen.

| | |
|---|---|
| **Eingabe** | MKV, MP4, M4V mit HEVC oder H.264, 8 oder 10 Bit |
| **Ausgabe** | MKV mit HEVC Main 10 |
| **Dolby Vision** | Profil 8 und 5. Profil 5 hat kein HDR10-Bild: Die Farben werden umgerechnet, heraus kommt Profil 8.1 mit HDR10 |
| **Wenig getestet** | Dolby Vision Profil 7 (wird nach 8.1 umgewandelt) |
| **Geht nicht** | Zeilensprung-Video, Intel-Macs |

Auf einem M4 läuft ein 4K-Film mit Entrauschen mit etwa 43 Bildern pro Sekunde, Full HD mit etwa 130.

## Installation

1. [RefineOwl.zip](https://github.com/krobipd/RefineOwl/releases/latest/download/RefineOwl.zip) ([aktuelles Release](https://github.com/krobipd/RefineOwl/releases/latest)) laden, öffnen
   und **RefineOwl** in den Ordner „Programme“ ziehen.
2. App öffnen. macOS blockiert sie beim ersten Mal, weil sie nicht mit einem kostenpflichtigen
   Apple-Entwicklerkonto signiert ist. Auf **Fertig** klicken.
3. **Systemeinstellungen > Datenschutz & Sicherheit** öffnen, nach unten scrollen und **Dennoch öffnen** klicken.

Das ist nur beim ersten Mal nötig, Updates installiert die App danach selbst. Wer mag, baut sie selbst (siehe unten).

## Presets und Einstellungen

*Standard 4K* und *Standard Full HD* sind eingebaut. Wer Qualität, Entrauschen, Ton oder Untertitel für eine Auflösung
ändern will, dupliziert eines davon. Änderungen im Hauptfenster gelten nur bis zum Beenden der App, das Preset selbst
bleibt, wie es ist.

<p>
<img src="docs/img/preset.png" width="330" alt="Ein Preset bearbeiten">
<img src="docs/img/settings.png" width="475" alt="Allgemeine Einstellungen">
</p>

In den Einstellungen stehen außerdem die eigenen Sprachen, der Zusatz im Dateinamen, was danach mit der Quelle
passiert (nichts oder Papierkorb) und der Ordner für Zwischendateien.

## Datenschutz

Kein Konto, keine Statistik. Ins Internet geht die App für drei Dinge, alle bei GitHub oder Homebrew:

- **Updates:** Einmal am Tag sucht sie nach einer neuen Fassung, lädt sie im Hintergrund und installiert sie beim Beenden.
  Nie, während sie kodiert. In den Einstellungen lässt sich das abschalten.
- **Tempo-Liste:** Beim Start liest sie [`chips.json`](chips.json). Darin steht je Chip, wie viele Abschnitte er am besten
  gleichzeitig kodiert. Einen Chip, der noch fehlt, misst die App einmal selbst (etwa 2 Minuten) und fragt danach, ob du das
  Ergebnis teilen willst. Dann öffnet sich ein ausgefülltes GitHub-Issue. Gesendet wird erst, wenn du es abschickst.
- **Fehlende Werkzeuge:** nur auf Knopfdruck.

Ohne Netz arbeitet die App genauso. Sie nimmt dann die zuletzt geladene Liste oder misst selbst.

## Selbst bauen

Nötig ist Xcode mit dem SDK von macOS 26.

```sh
./build.sh --install       # baut RefineOwl.app und kopiert sie nach /Applications
tests/model.sh             # Presets, Sprachen, Dateinamen (Sekunden)
tests/edge-cases.sh        # ungewöhnliche Quellen, mit ffmpeg erzeugt (einige Minuten)
```

| Pfad | Inhalt |
|---|---|
| `Sources/VTCore` | der ganze Ablauf: Analyse, Plan, Kodieren, Dolby Vision, Prüfungen |
| `Sources/VTOberflaeche` | Oberfläche (SwiftUI), Warteliste, Presets, Einstellungen |
| `Sources/vtenc` | Hilfsprogramm mit Dekoder, Rauschfilter und Encoder |
| `Sources/vtk` | Version für die Kommandozeile |
| `Lokalisierung` | Übersetzungen |

## Übersetzungen

Klingt eine Formulierung in deiner Sprache falsch? Jede Sprache ist eine einfache Textdatei in
`Lokalisierung/uebersetzungen`, eine nummerierte Zeile je Text. Korrekturen sind als Issue oder Pull Request willkommen.

## Änderungen

Alle Änderungen stehen in [CHANGELOG.md](CHANGELOG.md) (englisch).

## Entwicklung unterstützen

RefineOwl ist kostenlos und quelloffen. Wenn dir die App hilft, freue ich mich über einen Kaffee:

[![Ko-fi](https://img.shields.io/badge/Ko--fi-Support-ff5e5b?style=for-the-badge&logo=ko-fi)](https://ko-fi.com/krobipd)
[![PayPal](https://img.shields.io/badge/Donate-PayPal-blue.svg?style=for-the-badge)](https://paypal.me/krobipd)

## Lizenz

[MIT](LICENSE). Die Szenenerkennung für Dolby Vision folgt [hdr-analyze](https://github.com/tinof/hdr-analyze) (MIT),
siehe [THIRD_PARTY.md](THIRD_PARTY.md). RefineOwl ist ein unabhängiges Projekt ohne Verbindung zu Apple, Dolby oder den
Herstellern der benutzten Werkzeuge. Dolby und Dolby Vision sind Marken der Dolby Laboratories.
