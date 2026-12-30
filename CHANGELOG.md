# Changelog

## 1.8.3

- Any film can be taken out of the list at any time, also while it is being worked on: right-click it, or mark it and press Command-Delete. Only that film stops, the others carry on. The original file is never touched
- Right-clicking a film with a problem also offers "Resume" and "Start Over"
- Films whose picture starts a thousandth of a second after the sound no longer stop with a wrong frame count. The empty frame that macOS puts in that gap is skipped, every real frame stays

## 1.8.2

- Films whose picture and sound all start a little after zero are no longer refused. Everything moves to the start together, including subtitles and chapters, so picture and sound stay in sync

## 1.8.1

- The film list works with the keyboard: arrow keys choose a film, the space bar opens its details or message. VoiceOver reads each film with its state and can also move and remove it
- Finished and removed films release their memory, which helps with long lists
- Modernized inside (Swift 6, current Apple video interfaces). Picture and speed stay the same

## 1.8.0

- Better Dolby Vision for films that only have HDR10, made for older films with HDR added later: dark scenes are lifted a little, large glaring areas are toned down and flat scenes get their highlights back. Only the Dolby Vision data changes, never the picture
- More reliable scene detection: flashes, sparks and fast motion are no longer taken for a new scene, and Dolby Vision data is written for more kinds of displays
- Films with HDR10+ or existing Dolby Vision are handled as before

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
