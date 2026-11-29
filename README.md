<p align="center">
  <b>English</b> · <a href="README.zh-CN.md">简体中文</a> · <a href="README.zh-TW.md">繁體中文</a> · <a href="README.ja.md">日本語</a>
</p>

<p align="center">
  <img src="docs/images/icon.png" width="112" alt="Clip">
</p>

<h1 align="center">Clip</h1>

<p align="center">
  <b>Tap ⌘ twice. Get the shot.</b><br>
  A free, open-source screenshot, screen recording and text recognition tool for Mac.<br>
  Everything happens on your Mac. No account, no uploads.
</p>

<p align="center">
  <a href="https://github.com/chengffei/clip/releases/latest"><img src="https://img.shields.io/github/v/release/chengffei/clip?label=release&color=007aff" alt="Latest release"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-1d1d1f" alt="macOS 14 or later">
  <img src="https://img.shields.io/badge/Apple%20silicon%20%2B%20Intel-universal-1d1d1f" alt="Universal">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-GPL--3.0-1d1d1f" alt="GPL-3.0"></a>
</p>

<p align="center">
  <a href="https://github.com/chengffei/clip/releases/latest/download/Clip-0.12.0.dmg"><b>Download</b></a> ·
  <a href="https://chengffei.github.io/clip/">Website and live demos</a> ·
  <a href="#build-from-source">Build from source</a>
</p>

<p align="center">
  <img src="docs/images/hero.png" width="760" alt="Clip capture overlay with a selection and a single toolbar">
</p>

## Let your AI see your screen

Clip has a built-in MCP server. Claude Code and other AI clients can see what you see, without the capture, save, drag-into-chat routine.

- **“Look at the screenshot I just took.”** Capture and mark up with ⌘⌘ as usual; your AI gets exactly that image, arrows and all.
- **“I’ll frame it for you.”** When the AI needs a closer look, Clip’s overlay opens and you frame it. No guessed coordinates, nothing private sneaking in.
- **“Circle what’s wrong.”** The AI draws boxes, arrows and notes on the screenshot and pins it on your screen.
- **“Read this window.”** Buttons, fields and text with their positions, more precise than OCR and far smaller than an image.

Connect in two steps: turn on **Settings › General › Allow AI Clients (MCP)**, then run

```sh
claude mcp add clip -- /Applications/Clip.app/Contents/MacOS/Clip mcp
```

Other clients take the JSON from **Copy MCP Config**. Tools: `get_latest_capture` and `list_recent_captures` (your last 10 shots, also as `clip://captures/` resources), `capture_interactive` (also `mode: "scrolling"` for a long screenshot you scroll through), `capture` and `capture_frames` (screen, window, region or last selection), `list_targets`, `recognize_text` (optionally with line boxes), `read_window_ui` (needs its own switch) and `show_to_user`. Images come back as JPEG by default; pass `format`, `max_side` or `include_image` to trade detail for context.

Everything is read-only apart from pinning a marked-up image for you: no clicking, no typing. Capture and recognition run on your Mac, the switch is off by default, only your user account can connect, and password fields are never read.

## Features

- **Starts with ⌘⌘.** Clip begins capturing as your first tap of ⌘ lifts, so the frozen screen is ready when the second lands. Tap ⌘ twice again and the shot is on your clipboard.
- **Frames exactly what you mean.** Hover a window to outline it to the pixel, on any display. Drag an edge and a loupe shows the pixel under it. Arrow keys nudge one point, and L brings back your last selection.
- **Makes the point.** Arrows, boxes, numbered steps, text and mosaic. Every mark stays editable until you copy, and every tool has a single-key shortcut.
- **Captures the whole page.** Scroll a long page or conversation at your own pace and Clip stitches as you go. Sticky headers appear once.
- **Reads text, even when Vision can’t.** Apple Vision reads first; if it comes up empty, Clip’s built-in model takes another pass. Both run on your Mac.
- **Keeps a reference in view.** Pin a capture, or the image on your clipboard, above every window. Make it see-through and let clicks pass to trace over a design.
- **Shows how it’s done.** Record a region as an MP4, or a GIF that plays right in a chat. The file is copied when you stop. Show Keys and Clicks draws shortcuts and clicks into the video.
- **Lets your AI look.** Claude Code and other MCP clients can take screenshots, list windows and read text through Clip. Read-only, on device, off until you turn it on.
- **Made for the Mac.** Native AppKit, about 15 MB, universal for Apple silicon and Intel. Keep your tools on the toolbar and tuck the rest into More.

Try each one in the browser first: the [website](https://chengffei.github.io/clip/#features) has an interactive demo for every feature.

## Privacy

A screenshot can catch anything: a private message, a bank balance, an email you haven’t sent. So Clip keeps every one of them on your Mac.

- **No account, no uploads, no analytics.** Captures go to your clipboard or a folder you choose.
- **Online only to check for updates.** When you click Check for Updates, Clip asks GitHub and jsDelivr for the latest version. Nothing else leaves your Mac.
- **AI access is off by default.** MCP talks over a local socket only your user account can open, and only after you switch it on in Settings.

## Install

1. Download [Clip-0.12.0.dmg](https://github.com/chengffei/clip/releases/latest/download/Clip-0.12.0.dmg) and drag Clip into Applications.
2. Clip is signed but not notarized, so macOS blocks the first launch. Open it, close the warning, then click **Open Anyway** in *System Settings › Privacy & Security*. Or run this once in Terminal:

   ```sh
   xattr -dr com.apple.quarantine /Applications/Clip.app
   ```
3. Allow two permissions when asked: **Accessibility** for the ⌘⌘ trigger and **Screen Recording** for capture.

Homebrew also works: `brew tap chengffei/tap && brew trust chengffei/tap && brew install --cask clip`, then do step 2.

Requires macOS 14 or later. The interface is in English, Simplified and Traditional Chinese, Japanese, Korean, German, French and Spanish.

## Get started

1. **Tap ⌘ twice.** The screen freezes. Drag a region, or click a window.
2. **Mark it up, if you like.** Pick a tool from the toolbar or press its key.
3. **Finish.** Tap ⌘ twice again to copy, or use the toolbar to save, pin, record, scroll or copy the text.

<details>
<summary><b>Shortcuts</b></summary>

| Action | Default |
|---|---|
| Region screenshot | ⌘ ⌘ (double-tap) |
| Copy to clipboard | ⌘ ⌘ again |
| Last selection | L |
| Cycle aspect ratio | R |
| Nudge the selection | Arrow keys, ⇧ for 10 points |
| Pin opacity | 1–9, 0 for 100% |
| Record, OCR, copy image text, pin, pin clipboard image, full screen, color picker | Set in Settings › Shortcuts |

Editor tools have single-key shortcuts, such as R for rectangle, A for arrow and T for text. Hover a tool to see its key.

</details>

## How it compares

Shottr is small but can’t record. CleanShot X does the most, for $35. PixPin is free and full of features, but closed source and 127 MB. Clip is free, open source and stays offline. See the [full table](https://chengffei.github.io/clip/#compare).

## Build from source

Requires Xcode 26 or later. The Command Line Tools alone can't build the SwiftUI macros used by the permission panel.

```sh
bash scripts/rebuild-and-open.sh   # build, sign, install to /Applications, launch
bash scripts/make-release.sh       # universal release → dist/Clip-<version>.dmg and .zip
swift test                         # 230+ tests; CLIP_SNAPSHOT_DIR=dir also writes toolbar/selection/settings PNGs
```

Trigger diagnostics are written to `~/Library/Logs/Clip/clip.log`. `Clip --diagnose` prints the permission state (Screen Recording is only accurate when launched from Finder).

## Contributing

- **Found a bug?** [Open an issue](https://github.com/chengffei/clip/issues/new?labels=bug) with your macOS version, Clip version and the steps to reproduce it.
- **Have an idea?** [Suggest it](https://github.com/chengffei/clip/issues/new?labels=enhancement) before writing code, so we can agree on the approach.
- **Sending code?** Bug-fix pull requests are welcome any time. Code contributions require agreeing to the [Contributor License Agreement](CLA.md).

## Credits

The built-in text recognition model is PP-OCRv6 small from [PaddleOCR](https://github.com/PaddlePaddle/PaddleOCR) (Apache-2.0), converted to Core ML. See `Resources/OCRModels/NOTICE`.

## License

[GPL-3.0](LICENSE). Clip began as a fork of capcap (MIT); see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

---

<sub>Made by Felix Atelier</sub>
