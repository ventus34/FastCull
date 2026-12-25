# FastCull

[![CI](https://github.com/ventus34/FastCull/actions/workflows/ci.yml/badge.svg)](https://github.com/ventus34/FastCull/actions/workflows/ci.yml)

Minimalist, zero-latency photo culling application for macOS 14.0+ (Sonoma / Sequoia), inspired by FastStone Image Viewer's keyboard-driven workflow.

## Screenshots

![FastCull photo review with exposure details in the status bar](docs/screenshots/photo-review.png)

![FastCull Save / Convert Image dialog with format, quality, and resizing options](docs/screenshots/save-convert.png)

## Features

- **Instant Keyboard Culling**: Single-keystroke Copy (`C`), Move (`M`), and Trash (`D` / `Backspace`) with optimistic UI updates and immediate advance to the next image. Holding Copy, Move or Trash triggers only one operation.
- **Color-Managed Rendering**: Decoded via `CGImageSource` with automatic EXIF orientation, preserved source `CGColorSpace` (sRGB, Display P3, AdobeRGB), and `CALayer` trilinear filtering.
- **Fast RAW Support**: Extracts embedded JPEG previews from `.cr2`, `.cr3`, `.nef`, `.arw`, `.dng`, `.raf`, `.orf`, `.rw2` files for instant culling.
- **Zero-Latency Preloading**: Sliding-window `NSCache` (512 MB limit) asynchronously preloading `i + 1`, `i + 2`, `i + 3`, and `i - 1`.
- **Resume the last review** from the start screen. FastCull remembers the last folder and photo between launches. If the photo is gone, it returns to the saved position in the sorted list or the last available photo.
- **Check exposure at a glance** with the lens, aperture, shutter speed, and ISO on the status bar. Hover over the filename for the full available EXIF details, dimensions, and file size.
- **Switch between five persistent target slots** with `1`–`5` (including keyboard layouts that require Shift to enter digits). The active slot shows the number of supported image files directly in its folder, including RAW and JPEG files counted separately. The count refreshes when the target changes, after file operations that affect it, and when FastCull becomes active.
- **Undo file operations** with `Cmd+Z`. File operations run in order, keep both files on a name collision, and retain up to 50 undo actions. Undo Copy sends the copy to the Trash if both the original and the copy are unchanged. Hover over the Undo button to see which action and file it will affect.
- **Safe Save / Convert**: Export validates the entered dimensions and requires a different destination from the source image. Replacing another file is supported; export is outside the culling Undo history.
- **Symbolic links to images**: Previews are available, while Copy, Move and Trash are disabled to protect the linked original.
- **1:1 Pixel Zoom & Pan**: Toggle Fit-to-Window ↔ 100% with `Z` or double-click, with smooth click-and-drag panning.
- **Previous / Next Mini Previews**: Toggle compact side previews flanking the current photo via the status bar button or `P`. Click either mini preview to jump to it.

## Keyboard Shortcuts

| Key | Action |
| --- | --- |
| `→` / `Space` | Next image |
| `←` | Previous image |
| `Page Down` | Jump forward 100 images |
| `Page Up` | Jump back 100 images |
| `Home` / `End` | Jump to first / last image |
| Click counter (`14 / 328`) | Type photo number to jump directly |
| `C` | Copy to active target folder & advance |
| `M` | Move to active target folder & advance |
| `D` / `Backspace` | Move to Trash & advance |
| `S` | Save / Convert image (format, resolution, downsampling) |
| `T` | Set target folder for active slot |
| `1` – `5` | Switch active target slot (prompts if empty) |
| `Cmd + Z` | Undo last Copy, Move, or Trash |
| `Z` / Double-click | Toggle Fit-to-Window ↔ 100% (1:1) |
| `P` | Toggle previous / next mini previews |
| `Cmd + O` | Open folder |
| `Return` | Resume the last review from the start screen, when available |

## Build & Run

```bash
# Build debug binary
swift build

# Run unit tests
swift test

# Run unit tests with Command Line Tools only (without Xcode.app)
swift test --disable-xctest --enable-swift-testing \
  -Xswiftc -plugin-path -Xswiftc /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing \
  -Xswiftc -F -Xswiftc /Library/Developer/CommandLineTools/Library/Developer/Frameworks \
  -Xlinker -F -Xlinker /Library/Developer/CommandLineTools/Library/Developer/Frameworks \
  -Xlinker -rpath -Xlinker /Library/Developer/CommandLineTools/Library/Developer/Frameworks

# Build release app bundle (build/FastCull.app)
./scripts/build-app.sh
open build/FastCull.app
```

To install a local build, quit FastCull and copy `build/FastCull.app` to `/Applications` in Finder. Open the installed copy from Applications.

## CI/CD & Releases

- **CI ([ci.yml](.github/workflows/ci.yml))**: Runs `swift test --enable-swift-testing`, builds `FastCull.app`, verifies `codesign`, and uploads `FastCull-macos.zip` as a workflow artifact on every push/PR to `main`.
- **Releases ([release.yml](.github/workflows/release.yml))**: Pushing a version tag (`v*`) builds a Universal Binary (`arm64` + `x86_64`), packages `.zip` and `.dmg` installers with `SHA256SUMS.txt`, and publishes a GitHub Release:

```bash
git tag v1.0.0
git push origin v1.0.0
```

To run the release workflow manually, enter an existing version tag. The workflow builds the commit the tag points to and verifies the tag before publishing.
