# AspectCrop

A dead-simple, native macOS image cropper for Apple Silicon. Built around one job: **crop to a precise aspect ratio** — with resize, rotate/flip, and zero quality loss on save.

![AspectCrop screenshot](screenshots/screenshot.png)

## Download

Grab the latest `AspectCrop.app.zip` from [Releases](../../releases/latest), unzip it, and drag **AspectCrop.app** into your `/Applications` folder.

No Xcode, no Homebrew, no dependencies. Just download, unzip, drag, done.

**First launch:** macOS will warn that the app is from an unidentified developer (it's ad-hoc signed, not notarized through the App Store). Right-click the app → **Open** → **Open** again. You only need to do this once.

**Requirements:** Apple Silicon Mac (M1 or later) running macOS 13 Ventura or newer. Intel Macs are not supported.

## Features

- **Aspect-ratio cropping** — the main event. Presets: Free, 1:1, 16:9, 9:16, 4:3, 3:4, 3:2, 2:3, 5:4, 4:5. Drag the box to reposition, drag a corner handle to resize (stays locked to the chosen ratio). Rule-of-thirds grid included.
- **Resize** — set an exact width/height in pixels, aspect-locked by default (unlock with the padlock for a free stretch). Quick 25/50/75/100% buttons. Works before *or* after cropping — resize the source first then crop, or crop first then resize the result. Uses Lanczos resampling for high-quality scaling in both directions.
- **Rotate & flip** — rotate left/right 90°, flip horizontal/vertical. Fully lossless (pixel repositioning, no re-encoding).
- **Correct photo orientation** — reads EXIF orientation from camera/phone photos and applies it automatically, so portrait shots never open sideways.
- **Reset** — instantly discard all edits and return to the original file.
- **No quality loss on save** — crop/resize/rotate operate on full-resolution pixels (never the on-screen preview). PNG/TIFF output is lossless; JPEG/HEIC is re-encoded at maximum quality (1.0). Source format and DPI metadata are preserved.
- **Formats**: JPEG, PNG, TIFF, BMP, GIF, HEIC, WebP.
- Open via the **Open** button (⌘O), drag-and-drop onto the window, or double-click/open-with from Finder.

## Usage

1. Open an image (⌘O, drag-drop, or Open With → AspectCrop).
2. Rotate/flip if needed (fixes upside-down or sideways shots).
3. Pick an aspect ratio and drag the crop box into place, then **Apply Crop**.
4. Optionally **Resize…** to an exact pixel size.
5. **Save…** (⌘S) and choose where to write the file.

Crop and resize can be applied in either order and as many times as you like — **Reset** always gets you back to the original.

## Building from source

Most people don't need this — the [Releases](../../releases/latest) page has a ready-to-run build. This is for anyone who wants to read, modify, or audit the code themselves.

Requirements: Xcode Command Line Tools (`xcode-select --install`). No full Xcode installation needed.

```sh
git clone https://github.com/jtco/aspectcrop.git
cd aspectcrop
./build.sh
open AspectCrop.app
```

`build.sh` compiles `Sources/CropApp.swift` (optimized, arm64), generates the app icon, assembles `AspectCrop.app`, and ad-hoc code-signs it — the same process used to produce the release build.

## Project layout

- `Sources/CropApp.swift` — the entire app (SwiftUI + AppKit + ImageIO + CoreImage). Single file by design — this is a small, focused tool.
- `Info.plist` — bundle metadata & declared document types.
- `build.sh` — build & package script.
- `make_icon.sh` — generates the app icon.

## Privacy

AspectCrop makes no network requests and collects no data. It reads and writes only the files you explicitly open or save.

## License

[MIT](LICENSE).
