# Notes for coding agents

Woodshed is a native macOS app: SwiftUI with AVFoundation and Core Audio, and no third-party Swift packages. This file covers installing it for someone, and changing it.

## Install it for the user

1. Check the requirements: macOS 15 or later (`sw_vers`) and Xcode 16 or later (`xcodebuild -version`). If `xcodebuild` complains about the command line tools, the user needs to install Xcode from the App Store, open it once, then run `sudo xcode-select -s /Applications/Xcode.app`. That command needs their password, so ask them to run it.
2. Install the tools: `brew install yt-dlp xcodegen`. If Homebrew is missing, point the user to https://brew.sh. Its installer needs their password.
3. Generate the project and build it from the repo root:
   ```sh
   xcodegen generate
   xcodebuild -project Woodshed.xcodeproj -scheme Woodshed -configuration Release -derivedDataPath build build
   ```
   Look for `** BUILD SUCCEEDED **`. The build runs `tools/get_fonts.sh`, which downloads two fonts from Fontshare into `Fonts/` (git-ignored). A failed download is only a warning.
4. Install and open it: quit Woodshed if it's running (`pgrep -x Woodshed`), then
   ```sh
   ditto build/Build/Products/Release/Woodshed.app /Applications/Woodshed.app
   open /Applications/Woodshed.app
   ```
5. Tell the user about the permissions in the README: recording audio from Spotify, and controlling Spotify. macOS asks the first time they paste a Spotify link.

The app is ad-hoc signed (`CODE_SIGN_IDENTITY: "-"`), so no Apple account or team is involved. Don't add a `DEVELOPMENT_TEAM`.

## Layout

| File | What's in it |
| --- | --- |
| `project.yml` | The xcodegen spec. Edit it, not `Woodshed.xcodeproj`, then run `xcodegen generate`. Commit both. |
| `Woodshed/WoodshedApp.swift` | App entry and `AppModel`: selection, library edits, tap tempo, loop commands, and the keyboard shortcuts (a local `NSEvent` monitor). |
| `Woodshed/ContentView.swift` | All the UI: the sidebar library, the song screen (header, waveform card with transport and loop controls, speed/filter strip). |
| `Woodshed/WaveView.swift` | The Canvas-drawn stereo waveform: bar grid, loop band, edge dragging, ⌘-drag panning. |
| `Woodshed/Player.swift` | `AVAudioEngine` playback with time-stretch (`AVAudioUnitTimePitch`) and filter (`AVAudioUnitEQ`). Loops are scheduled as a lead-in slice plus a looping buffer. |
| `Woodshed/Fetcher.swift` | Turns input into a song: Spotify (drives the Spotify app over AppleScript and records it), YouTube and search (runs yt-dlp). |
| `Woodshed/ProcessTap.swift` | Core Audio process tap that records one app's output, muted. |
| `Woodshed/Tempo.swift` | BPM and downbeat detection. |
| `Woodshed/Library.swift` | `Song` model and the library index at `~/Music/Woodshed/library.json`. |
| `Woodshed/FP.swift` | Design tokens, fonts, and styled controls (buttons, faders, cards). |
| `tools/make_icon.swift` | Draws the app icon into the asset catalog: `swift tools/make_icon.swift`. |
| `tools/get_fonts.sh` | Fetches the fonts. Runs as a build phase; safe to run by hand. |

## Conventions

- The song screen must fit the window without scrolling. Only the close-up waveform stretches; everything else has a fixed height. Check at the minimum window size (1040 × 680).
- Every key shortcut also needs a button or menu item, and a line in the keyboard popover (`keysHelp` in `ContentView.swift`) and the README table.
- Shortcuts are ignored while a text field or a dialog has focus. Keep it that way, or typing a space in a field will start playback.
- Use the `FP` styles (`FPButton`, `fpCard`, `fpCaption`, and so on) rather than default controls, so the look stays consistent.
- The user's songs live in `~/Music/Woodshed`. Never write test data there without backing up `library.json` first and restoring it after.
- There's no test suite. Verify a change by building and using the app.
