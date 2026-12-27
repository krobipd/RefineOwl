# Changelog

## 1.7.0

- Films in Dolby Vision profile 5 (common with streaming releases) are supported: the colors are converted while encoding and the result is Dolby Vision profile 8.1 with HDR10. The Dolby Vision scene data is kept

## 1.6.0

- Updates install themselves: the app looks for a new version once a day, loads it in the background and installs it when you quit, never while it is encoding. Can be switched off in the settings
- Known chips no longer need the one-time speed measurement, their values come from a shared list. New chips can be added with one click
- Quitting with a paused list no longer claims that films are still being encoded, and the Mac may sleep while the list is paused
- Clicking a finished film shows its result instead of a progress bar
- Links to support the development in the settings

## 1.5.0

First public release.

- Presets per resolution (4K, Full HD, 720p, SD) with quality, denoising, black bars, Dolby Vision, audio and subtitles
- Settings for languages, file name suffix, source to Trash and the folder for temporary files
- Folders also take MP4 and M4V
