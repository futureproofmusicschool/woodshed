# Woodshed

A Mac practice looper for musicians. Get a song from Spotify or YouTube, then loop bars, slow it down without changing the pitch, and filter out the bass (or hear only the bass) while you play along.

- **Get songs** by pasting a Spotify track link, a YouTube link, or just typing a song name.
- **Tempo grid** with bar numbers, found automatically. Tap tempo and grid nudges are there for live drummers who drift.
- **Loops** of 1 to 32 bars, or any stretch you drag. Drag the edges and nudge them 10 ms at a time. Save the loops you come back to.
- **Speed** from 25% to 125% with the pitch held.
- **Filter** sweeps from low-pass to high-pass, with presets for "Cut the bass" and "Bass only".
- **Stems** lets you mute Bass, Other and Vocals independently. Drums stay on. Splitting tracks requires **iZotope RX 12 Music Rebalance**.

Songs are kept in `~/Music/Woodshed`.

## Practise with stems

For tracks you have permission to process, click **Split stems** to run the installed iZotope RX 12 Music Rebalance Audio Unit. You can keep practising or switch songs while the split runs. Only one split runs at a time. Cancel discards the unfinished files.

Click a part to mute or restore it. **Other** includes keys, guitar and instrumental leads. **Original mix** clears the mutes and plays the source recording. Woodshed remembers your choices per song.

The four uncompressed files live in `~/Music/Woodshed/Stems` and use about 85 MB per minute at 44.1 kHz stereo. Reopening a song uses these files without running RX. Deleting the song moves its stems to the Trash too.

## Requirements

- A Mac with macOS 15 (Sequoia) or later, Apple Silicon or Intel
- Xcode 16 or later (from the App Store)
- [Homebrew](https://brew.sh)
- The Spotify desktop app, for Spotify links
- **Required only for stem splitting** — Install and activate the **iZotope RX 12 Music Rebalance Audio Unit (AU)** on your Mac. Woodshed doesn't include RX. All other features, including playback of previously saved stems, work without it.

No Apple developer account is needed: the app is signed to run on the Mac that builds it.

## Install

If you're asking a coding agent to do this for you, point it at [AGENTS.md](AGENTS.md). It has the same steps plus notes for changing the code.

```sh
brew install yt-dlp xcodegen
git clone https://github.com/futureproofmusicschool/woodshed.git
cd woodshed
xcodegen generate
xcodebuild -project Woodshed.xcodeproj -scheme Woodshed -configuration Release -derivedDataPath build build
ditto build/Build/Products/Release/Woodshed.app /Applications/Woodshed.app
open /Applications/Woodshed.app
```

The build downloads the app's two typefaces, [Satoshi](https://www.fontshare.com/fonts/satoshi) and [Tanker](https://www.fontshare.com/fonts/tanker), from Fontshare. They're free to use but aren't ours to redistribute, so they aren't in this repo. If the download fails, the app still builds and uses the system font.

To update later, run `git pull` and the last three commands again.

## Permissions

The first time you use each feature, macOS asks:

- **Spotify links:** Woodshed records the Spotify app's sound directly (muted, in the background, in real time), so it asks to **record audio from other apps**. It also asks to **control Spotify**, to tell it which song to play.
- **YouTube links and song names** need no permissions. They download in seconds through yt-dlp.

If you said no by mistake, turn it back on in **System Settings → Privacy & Security** (Screen & System Audio Recording, and Automation).

## Use

| Key | Does |
| --- | --- |
| Space | Play and stop. Play carries on from the playhead. |
| E | Edit end, or finish editing and follow the playhead again |
| J | Start or stop repeating the loop join |
| Shift Option ← / → | Move the end to the previous or next transient in Edit end |
| Return | Back to the loop start |
| ← → | One bar back or on |
| L | Loop on or off |
| 1 2 4 8 | Loop that many bars |
| [ ] | Move the loop back or on by its length |
| - = | Halve or double the loop |
| Shift ← → / Option ← → | Loop start / end 10 ms earlier or later |
| T | Tap the tempo |
| ⌘-drag | Slide the close-up along the song |

For a long chorus, set a rough loop and press **E**. The close-up stays at the end, even when playback wraps. Gold ticks show nearby attacks detected from the recording. Click the close-up to place the end, drag its handle freely, step between attacks with Shift Option and the arrow keys, or fine-tune in 10 ms steps with Option and the arrow keys. **J** repeats the last two seconds into the first 1.5 seconds, shortened for small loops. Adjust the end while listening. Each new pass uses the latest edit. Press **J** again or **Space** to stop and return to your previous position. Press **E** again to restore the normal zoom. Use **Save loop** to keep the adjusted range.

Drag a loop's purple edges to move them. The Snap button snaps them to the beat grid; holding Shift while dragging does the opposite.

Control-click a song in the library to rename or delete it.

## Troubleshooting

- **"YouTube downloads need yt-dlp."** Run `brew install yt-dlp`. If YouTube downloads start failing later, run `brew upgrade yt-dlp`, because YouTube changes often.
- **Spotify recordings are silent.** Check the audio recording permission above, and make sure the Spotify desktop app is installed and signed in.
- **`xcodegen: command not found`.** Run `brew install xcodegen`.
- **`xcodebuild` says it needs Xcode.** Install Xcode, open it once, then run `sudo xcode-select -s /Applications/Xcode.app`.

## A note on using it

Woodshed is for personal practice. Recording from Spotify and downloading from YouTube may be against those services' terms of use. You're responsible for how you use it and for respecting the rights of the artists you're learning from.

## License

[MIT](LICENSE), © Futureproof Music School. The fonts are not covered by this license; they're under Fontshare's own license.
