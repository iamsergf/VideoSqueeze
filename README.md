# VideoSqueeze

**English** · [Русский](README.ru.md)

A native macOS app that makes videos much smaller without making them look worse. Drop files in, press **Compress**, get MP4s next to the originals.

Under the hood it's the same kind of encoder online converters use, **x265**, running locally on your Mac: nothing is uploaded anywhere.

![VideoSqueeze compressing three videos](docs/running.png)

| By quality | By size: no bigger than 8 MB each |
|---|---|
| ![Finished queue: 102.4 MB became 49.8 MB](docs/done.png) | ![Size mode: every file under 8 MB](docs/size.png) |

The interface is in Russian.

## Features

- **Drag & drop** one or many videos (MOV, MP4, M4V and anything else macOS can play)
- **By quality** (default): three levels, like online converters. Resolution stays as in the original
  - **Optimal**: looks like the original, typically several times smaller (14× in the test below)
  - **Small**: barely noticeable difference, about half of Optimal
  - **Smallest**: for sending, about a third of Optimal
- **By size**: "no bigger than N MB". Resolution is lowered only as much as needed, never below 480p. If the limit can't be met without turning the video into mush, the app doesn't produce garbage: it tells you the realistic minimum instead
- **Three encoders**
  - **HEVC — best compression** (x265, default): smallest files; 1080p encodes about 2–3× faster than real time on Apple Silicon
  - **HEVC — fast** (Apple hardware encoder): done in seconds, files about 2× larger
  - **H.264 — compatibility**: plays everywhere, even on very old devices; largest files
- Keeps rotation of phone videos and HDR from iPhone (HDR goes through the hardware encoder as 10-bit HEVC)
- Universal app: Apple Silicon and Intel

## How much smaller?

A 15-second 1080p iPhone-style clip (27 MB). Quality is measured with [VMAF](https://github.com/Netflix/vmaf) (95+ looks identical to the original, below ~85 artifacts become obvious):

| Encoder / level | Size | VMAF |
|---|---|---|
| x265, Optimal | 1.9 MB | 94 |
| x265, Small | 1.0 MB | 92 |
| x265, Smallest | 0.6 MB | 89 |
| Hardware HEVC, Optimal | 4.2 MB | 94 |
| H.264, Optimal | 10.5 MB | 94 |

In "by size" mode with a 5 MB limit: a 15-second clip stays in 1080p, a 2-minute one becomes 480p, and a 10-minute one is refused with a hint that it needs at least ~20 MB.

## Download

1. Grab **VideoSqueeze.zip** from the [latest release](../../releases/latest).
2. Unzip it and move **VideoSqueeze.app** to **Applications**.
3. The first launch will be blocked, because the app is not notarized by Apple (that requires a paid developer account). To allow it:
   - Try to open the app once, then go to **System Settings → Privacy & Security**, scroll down and click **Open Anyway**.
   - Or run this in Terminal:
     ```bash
     xattr -dr com.apple.quarantine /Applications/VideoSqueeze.app
     ```

Requires **macOS 14 Sonoma** or newer.

## Build from source

You need Xcode (or the Xcode Command Line Tools with the macOS SDK), plus `cmake` and `nasm` for building x265:

```bash
brew install cmake nasm
git clone https://github.com/iamsergf/VideoSqueeze.git
cd VideoSqueeze
./build.sh
```

The first build downloads x265 from its [official repository](https://bitbucket.org/multicoreware/x265_git) and compiles it (a few minutes). The app is written to `build/VideoSqueeze.app`, and a zip for releases to `build/VideoSqueeze.zip`. The version number comes from the `VERSION` file.

There's also a headless mode for scripting:

```bash
build/VideoSqueeze.app/Contents/MacOS/VideoSqueeze --cli input.mov output.mp4 level=small
```

Options: `engine=x265|hw|h264`, `level=optimal|small|smallest`, `size=<MB>` (size mode), `720` (limit to 720p).

## Project layout

| File | What's inside |
|---|---|
| `Sources/Compressor.swift` | Compression logic: levels, size mode, reading and writing with AVFoundation |
| `Sources/X265Encoder.swift` | x265 wrapper: frames in, MP4-ready HEVC samples out |
| `Sources/AppModel.swift` | File queue and state |
| `Sources/ContentView.swift` | SwiftUI interface |
| `Sources/main.swift` | Entry point and CLI mode |
| `scripts/build-x265.sh` | Builds a static universal libx265 |
| `build.sh` | Builds the universal .app and the release zip |

## License

[GNU GPL v2](LICENSE). The app includes [x265](https://www.x265.org), which is distributed under the GPL v2, so the app is under the same license. Versions up to 1.1 were released under MIT.
