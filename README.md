<p align="center"><img src="icon/icon.png" width="128" alt="TabsFast icon"></p>

# TabsFast

A macOS menu bar app for playing along with whatever Spotify is playing. It shows the song's key in the menu bar,
and a click opens the guitar tab on [Songsterr](https://www.songsterr.com).

![The TabsFast menu for Eric Clapton's Tears in Heaven](docs/screenshot.png)

## What it shows

- **The key in the menu bar**: the song's key, or keys when it modulates ("A", "f♯", "G mixolydian",
  "A, B♭"). The pick icon means Songsterr has a tab for the song. Left click opens the tab; right click opens the menu.
- **Chords per section**, from Songsterr's chord sheet, with the capo position.
- **Scales per section**, worked out from the notes of the rhythm guitar part of the tab. For tunings that shift
  every string by the same amount (like E♭ standard), it also names the scale as fingered in standard tuning.
- **Practice charts**: the main chord loop in each key, opened as a backing track with the matching scale on
  [caged](https://boxed.github.io/caged/).
- **Chords from the audio**: when Songsterr has no chord sheet, TabsFast finds the song on YouTube and recognizes
  the chords with the pretrained [BTC](https://github.com/jayg996/BTC-ISMIR19) model. Results are cached, so each
  song is analyzed once.

Keys are detected from the chords: major and minor, the modes (dorian, mixolydian, lydian, phrygian), harmonic minor
and phrygian dominant, spelled with the right sharps or flats for the key.

## Install

Download `TabsFast.zip` from the [latest release](https://github.com/boxed/tabs-fast/releases/latest), unzip it,
and move `TabsFast.app` to Applications.

The app is not notarized, so macOS refuses to open it the first time. Either right-click it and choose **Open**, or
run:

```sh
xattr -dr com.apple.quarantine /Applications/TabsFast.app
```

The first time it runs, macOS asks whether TabsFast may control Spotify: it needs that to read the current song.

### Requirements

- macOS 12 or later
- The Spotify desktop app
- For chord recognition from audio (optional): [uv](https://docs.astral.sh/uv/), [ffmpeg](https://ffmpeg.org) and
  [Node.js](https://nodejs.org), for example `brew install uv ffmpeg node`. The first analysis downloads PyTorch and
  friends, which takes a while.

## Build from source

```sh
./build.sh
open build/TabsFast.app
```

This needs the Xcode command line tools. The script clones BTC into `vendor/` and builds `build/TabsFast.app`.

The icon is drawn by `icon/make_icon.swift`; to regenerate it, run `swift icon/make_icon.swift OUT_DIR` and pack the
PNGs into `icon/AppIcon.icns` with `iconutil`.

## License

MIT, see [LICENSE](LICENSE). The bundled BTC model and code are MIT licensed too, by Jonggwon Park.
