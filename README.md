<div align="center">

<img src="Symbol/RefineOwl.svg" width="160" alt="RefineOwl icon">

# RefineOwl

**Makes films smaller and cleaner on Apple silicon: denoise, crop, keep or add Dolby Vision, encode to HEVC**

**Release:** [![Release](https://img.shields.io/github/v/release/krobipd/RefineOwl?sort=semver&label=Release&color=2ea44f)](https://github.com/krobipd/RefineOwl/releases/latest) [![Downloads](https://img.shields.io/github/downloads/krobipd/RefineOwl/RefineOwl.zip?label=Downloads&displayAssetName=false&color=2ea44f)](https://github.com/krobipd/RefineOwl/releases)

**Build:** [![Build](https://github.com/krobipd/RefineOwl/actions/workflows/build.yml/badge.svg)](https://github.com/krobipd/RefineOwl/actions/workflows/build.yml) ![macOS 26+](https://img.shields.io/badge/macOS-26%2B-000000?logo=apple&logoColor=white) ![Apple silicon](https://img.shields.io/badge/Apple%20silicon-only-555555) [![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

**Support:** [![Ko-fi](https://img.shields.io/badge/Ko--fi-Support-ff5e5b?logo=ko-fi)](https://ko-fi.com/krobipd) [![PayPal](https://img.shields.io/badge/Donate-PayPal-blue.svg)](https://paypal.me/krobipd)

[Deutsche Beschreibung](README.de.md)

</div>

---

RefineOwl is a native Mac app that re-encodes films using Apple's own hardware: the media engine decodes and
encodes, and Apple's temporal noise filter removes grain and noise in between. Drop in one film or a whole
folder, press **Start All**, and collect the finished files.

![Main window](docs/img/main-window.png)

## Features

- **Denoising in hardware** with Apple's temporal noise filter. *Auto* measures the noise of each film at 20
  places and picks the strength; Light, Medium, Strong or a strength of your own are one click away.
- **Dolby Vision and HDR10+ are kept.** For films that only have HDR10, RefineOwl can create Dolby Vision
  (profile 8.1), from HDR10+ data if present and from its own brightness measurement. Films with plain HDR10 are
  also tuned scene by scene: dark scenes a little brighter, glaring areas calmer, flat scenes with more highlights.
- **Black bars** are detected and removed before encoding.
- **Audio is never re-encoded.** The best track in your languages is copied as it is, plus a 5.1 track if you
  like. Forced subtitles and chapters come along.
- **Presets per resolution.** 4K, Full HD, 720p and SD each get their own settings, and the app assigns every
  film by itself.
- **A real queue.** While one film is encoding, the next one is already being read in. The list survives a restart. Any film can be taken out at any time without stopping the others.
- **Checked results.** Frame count, HDR values, audio timing and tracks are verified before the film is moved to
  its destination. If a step fails, the app says what happened and continues from there where possible.
- **37 languages**, following your system language.

## Requirements

- A Mac with Apple silicon and **macOS 26** or later
- ffmpeg, MKVToolNix, dovi_tool and hdr10plus_tool. If something is missing, the app installs it through
  [Homebrew](https://brew.sh), including Homebrew itself.
- Free space for temporary files: up to twice the size of the film. Another drive can be chosen in Settings.

| | |
|---|---|
| **Input** | MKV, MP4, M4V with HEVC or H.264, 8 or 10 bit |
| **Output** | MKV with HEVC Main 10 |
| **Dolby Vision** | Profiles 8 and 5. Profile 5 has no HDR10 picture: the colors are converted, the result is profile 8.1 with HDR10 |
| **Little tested** | Dolby Vision profile 7 (is converted to 8.1) |
| **Not supported** | Interlaced video, Intel Macs |

On an M4, a 4K film runs at about 43 frames per second with denoising, Full HD at about 130.

## Installation

1. Download [RefineOwl.zip](https://github.com/krobipd/RefineOwl/releases/latest/download/RefineOwl.zip) (the [latest release](https://github.com/krobipd/RefineOwl/releases/latest)),
   open it and move **RefineOwl** to your Applications folder.
2. Open the app. macOS blocks it the first time, because it is not signed with a paid Apple developer account.
   Click **Done**.
3. Go to **System Settings > Privacy & Security**, scroll down and click **Open Anyway**.

This is only needed the first time; after that the app installs updates itself. If you prefer, build it yourself (see below).

## Presets and settings

*Standard 4K* and *Standard Full HD* are built in. Duplicate one of them to change quality, denoising, audio or
subtitles for a resolution. Changes in the main window only apply until you quit the app; the preset stays as it is.

<p>
<img src="docs/img/preset.png" width="330" alt="Editing a preset">
<img src="docs/img/settings.png" width="475" alt="General settings">
</p>

Settings also cover your languages, the suffix of the file name, what happens to the source afterwards
(nothing, or move it to the Trash) and the folder for temporary files.

## Privacy

No account, no telemetry. The app goes online for three things, all of them on GitHub or Homebrew:

- **Updates:** once a day it looks for a new release, loads it in the background and installs it when you quit. Never while
  it is encoding. You can switch this off in the settings.
- **Speed list:** at launch it reads [`chips.json`](chips.json), which tells it how many segments each chip encodes best at
  the same time. A chip that is not listed yet is measured once on your Mac (about 2 minutes). The app then asks whether you want
  to share the result. That opens a filled-in GitHub issue, and nothing is sent until you submit it.
- **Missing tools:** installed only when you ask it to.

Without a network connection the app works the same; it then uses the list it loaded last or measures on its own.

## Building

Needs Xcode with the macOS 26 SDK.

```sh
./build.sh --install       # builds RefineOwl.app and copies it to /Applications
tests/model.sh             # presets, languages, file names (seconds)
tests/edge-cases.sh        # unusual sources, generated with ffmpeg (a few minutes)
```

| Path | Content |
|---|---|
| `Sources/VTCore` | the whole process: analysis, plan, encoding, Dolby Vision, checks |
| `Sources/VTOberflaeche` | user interface (SwiftUI), queue, presets, settings |
| `Sources/vtenc` | helper that runs decoder, noise filter and encoder |
| `Sources/vtk` | command line version |
| `Lokalisierung` | translations |

Code comments and log files are in German.

## Translations

Found a wording that sounds wrong in your language? Every language is a plain text file in
`Lokalisierung/uebersetzungen`, one numbered line per text. Corrections are welcome as an issue or pull request.

## Changelog

All changes are listed in [CHANGELOG.md](CHANGELOG.md).

## Support Development

RefineOwl is free and open source. If you find it useful, consider buying me a coffee:

[![Ko-fi](https://img.shields.io/badge/Ko--fi-Support-ff5e5b?style=for-the-badge&logo=ko-fi)](https://ko-fi.com/krobipd)
[![PayPal](https://img.shields.io/badge/Donate-PayPal-blue.svg?style=for-the-badge)](https://paypal.me/krobipd)

## License

[MIT](LICENSE). Scene detection for Dolby Vision follows [hdr-analyze](https://github.com/tinof/hdr-analyze)
(MIT), see [THIRD_PARTY.md](THIRD_PARTY.md). RefineOwl is an independent project and not affiliated with Apple,
Dolby or the makers of the tools it uses. Dolby and Dolby Vision are trademarks of Dolby Laboratories.
