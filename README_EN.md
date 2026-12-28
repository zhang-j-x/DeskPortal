<p align="center">
  <img src="Resources/AppIcon_1024.png" width="128" height="128" alt="DeskPortal Icon" />
</p>

<h1 align="center">DeskPortal</h1>

<p align="center">
  A lightweight, zero-dependency native macOS 3-in-1 desktop productivity workspace:<br/>
  <strong>Desktop Folder Portal · Zed-Style Text/JSON Editor &amp; Diff · Global Clipboard, Screenshot Pin &amp; Offline OCR</strong>
</p>

<p align="center">
  <a href="./README.md">中文</a> · <strong>English</strong>
</p>

<p align="center">
  <a href="https://github.com/zhang-j-x/DeskPortal/releases/latest">
    <img src="https://img.shields.io/github/v/release/zhang-j-x/DeskPortal?style=flat-square&color=0ea5e9&label=Download" alt="Release" />
  </a>
  <img src="https://img.shields.io/badge/macOS-13.0%2B-black?style=flat-square&logo=apple" alt="macOS 13+" />
  <img src="https://img.shields.io/badge/Swift-5.9%2B-orange?style=flat-square&logo=swift" alt="Swift" />
  <img src="https://img.shields.io/badge/License-MIT-green?style=flat-square" alt="MIT" />
</p>

---

## Preview

### 1. File Management (Desktop Folder Portal · iCloud-Free · Multi-Tab)
![DeskPortal File Management Preview](docs/images/portal-preview-en.png)

### 2. Text & JSON Editor (Zed-Style Code Editor · Search Highlight · Char-Level Diff)
![DeskPortal Editor & Diff Preview](docs/images/editor-diff-preview-en.png)

### 3. Global Clipboard (Auto-Capture · Pinned Screenshot Annotation · Text Notes · Offline OCR)
![DeskPortal Clipboard & OCR Preview](docs/images/clipboard-ocr-preview-en.png)

---

## Download & Install

Download the latest **`DeskPortal-v1.0.0-macOS-arm64.dmg`** from [GitHub Releases](https://github.com/zhang-j-x/DeskPortal/releases/latest), open the DMG, and drag `DeskPortal.app` into your `Applications` folder.

> Since this build is ad-hoc signed, if macOS Gatekeeper warns on first launch, click **Open Anyway** in *System Settings → Privacy & Security* or run `xattr -cr /Applications/DeskPortal.app`.

---

## Features

### 1. Desktop Folder Portal (Keep iCloud Desktop Clean)
- **True Desktop Layer Pinning**: Sits natively above your wallpaper and strictly beneath normal app windows. One-click toggle for **Float on Top** and **Lock Position & Size**.
- **Isolated Local Workspace**: Maps to `~/LocalDesk` by default (outside iCloud Desktop sync) with **multi-tab subfolder workspaces** (`default` + custom tabs mapped to `~/LocalDesk/<name>`, bi-directionally synced with Finder).
- **Effortless Drag & Drop**: Drag files in (move by default, hold `Option` to copy), drag files out to any app, or drop files directly onto another tab chip.
- **Fast Async Search & One-Click Copy Path**: Instant current-folder or debounced off-main-thread cross-tab search, file-type category pills, multi-column sorting, list/grid views, pinned files, Quick Look (`Space`), and one-click **Copy Full Path** from the header bar, hover row icon, tab/file context menus, and footer.

### 2. Zed-Style Text/JSON Editor & Side-by-Side Diff
- **Open Existing Files & Paste-to-Note**: Open local `.json`, `.yml`, `.log`, `.md`, or `.txt` files via the folder button, Files right-click menu ("Open in Text Editor"), or drag-and-drop—with binary-file protection, mtime conflict-checked write-back, and a compact **`⌄` file switcher dropdown** for juggling many tabs. Press `Ctrl + V` to auto-create persisted notes from clipboard.
- **Zed-Inspired Code Experience**: Crisp line-number gutter (active line highlight), live syntax highlighting (JSON/YAML keys, strings, numbers, booleans, comments), full `⌘Z/⌘C/⌘V/⌘A` shortcuts, and one-click **Pretty-print / Minify JSON**.
- **Live Search Highlight & Jump**: Highlights all matches in yellow and the active match in orange with smooth scroll-to-match & native find indicator, plus `↑/↓`, Enter jump, Replace, and Replace All.
- **Pop-Out Editor & Char-Level Diff**: Double-click any note tab to pop out a Zed One Dark large editor; click **`Diff`** for a side-by-side comparison window with **inline character-level diff highlights (green additions / red deletions)**, "Changes only" filter, and one-click **Format Both JSON**.

### 3. Global Clipboard & Quick Notes
- **Privacy-Aware Auto-Capture**: Press `Ctrl + V` (or `⌘V` in Clipboard tab) to store snippets or lossless PNG screenshots; optional ⚡ auto-capture automatically ignores concealed/transient entries from password managers (1Password, Keychain, Bitwarden).
- **Organize & Export**: Click to copy back (lossless PNG for images), pin important items, clear unpinned or all items, rename-save into any workspace folder tab, or pin any text snippet onto your screen as a floating note.

### 4. Snipaste-Grade Freeze-Screen Capture, Full Annotation Suite & Offline OCR
- **Silky Freeze-Screen Capture (`⌥A`) & Single-Drag (`⌥ + Left Drag`)**: Uses native `ScreenCaptureKit` for in-process 2x Retina capture + GPU `CAShapeLayer` 120fps selection. Press `⌥A`, drag, and release to **pin right in place with the edit bar visible**—never selects underlying text and never suffers from clipboard race conditions.
- **Multi-Image Compare Pinning**: Open multiple borderless floating image pins simultaneously—pixel-aligned scroll-wheel zoom (razor sharp on both 1x and 2x displays), free dragging, and **55% ghost opacity** overlay comparison.
- **Snipaste-Style 8-Tool Annotator & Offline OCR**: Draw **rectangles, ellipses, filled/open arrows, freehand pen, translucent highlighter, mosaic blur, ①②③ step badges, and transparent-background text labels** with an **8-color palette, 3 stroke/font sizes, `⌘Z`/`⇧⌘Z` undo/redo, and Clear All**, composited at full Retina resolution; offline Chinese & English OCR via Apple Vision.

### 5. Customizable Shortcuts, Liquid Glass UI & Persistent Local Signing
- **Customizable Global Shortcuts (`⌘,`)**: Accessible from both the menu bar and the `...` menu—record custom combinations (including `F1–F12`) for Screenshot and Quick Peek with conflict detection and Reset Defaults.
- **Liquid Glass & Bilingual**: 4 built-in frosted glass themes (**Midnight / Adaptive / Glacier / Minimal**), opacity presets, and live **English / 简体中文** switching with zero restart.
- **Native Integration & Persistent Signing**: Menu bar utility with native **Launch at Login** (`SMAppService`), plus `scripts/setup_codesign.sh` to create a trusted local code signing certificate so macOS permissions persist across rebuilds.

---

## Keyboard Shortcuts

| Shortcut | Action |
| :--- | :--- |
| `Option + A` *(customizable)* | Snipaste-style freeze-screen region capture; release to pin in place with edit bar (`Right-click` / `Esc` to cancel) |
| `Option + D` *(customizable)* | Globally summon DeskPortal to front / press again (or `Esc`) to return to desktop layer |
| `Option + Left Drag` | Single-drag region screenshot from cursor position and auto-pin |
| `⌘,` | Open Global Shortcut Settings |
| `Ctrl + V` | Auto-create a text note in Editor mode, or paste into Clipboard tab |
| `⌘V` | Paste clipboard as file in Files, add entry in Clipboard, or paste text in Editor |
| `⌘F` | Focus search bar / toggle Find & Replace |
| `⌘Z` / `⇧⌘Z` / `⌘C` | Undo / Redo annotation / Copy annotated Retina PNG inside image pin |
| `↑ / ↓` / `Enter` / `Space` | Navigate / Open / Quick Look preview |
| `⌘⌫` | Move selected items to Trash |

---

## Requirements & Build

- **OS**: macOS 13.0+ (Apple Silicon native; in-process `ScreenCaptureKit` uses macOS 14.0+ with automatic fallback on 13.x)
- **Toolchain**: Swift 5.9+ (Xcode or Command Line Tools)

```bash
# Clone the repository
git clone https://github.com/zhang-j-x/DeskPortal.git
cd DeskPortal

# (Recommended, once) Create & trust local code signing cert so macOS permissions persist across rebuilds
./scripts/setup_codesign.sh

# Run core engine unit tests
swift test

# Build app bundle to dist/DeskPortal.app
./scripts/build_app.sh

# Build, verify signature, install to /Applications/DeskPortal.app, and launch
./scripts/build_app.sh --install
```

---

## Project Structure

```text
DeskPortal/
├── Package.swift                       # Swift Package Manager manifest (zero external deps)
├── README.md                           # Chinese documentation
├── README_EN.md                        # English documentation
├── LICENSE                             # MIT License
├── scripts/
│   ├── setup_codesign.sh               # One-time local code signing certificate setup
│   └── build_app.sh                    # Build, strict codesign verify, bundle .app & install
├── docs/images/                        # Clean zero-privacy bilingual preview images
├── Resources/
│   ├── AppIcon_1024.png                # 1024px source icon
│   └── AppIcon.icns                    # macOS multi-resolution iconset
├── Tests/DeskPortalCoreTests/
│   └── DeskPortalCoreTests.swift       # Core engine XCTest suite (Path/JSON/Search/Diff)
└── Sources/
    ├── DeskPortalCore/
    │   └── CoreEngines.swift           # Path validation, JSON tools, search & Myers char-level Diff
    └── DeskPortal/
        ├── AppMain.swift               # Entry point, menu bar, Edit shortcuts & launch-at-login
        ├── L10n.swift                  # Live English/Chinese localization engine
        ├── Models.swift                # Config, categories, sorting, themes & icon cache
        ├── FolderStore.swift           # Directory watcher, async cross-tab search & file ops
        ├── ClipboardStore.swift        # Lossless PNG clipboard, privacy filter & Vision OCR
        ├── EditorStore.swift           # Note persistence, local file open/binary guard & write-back
        ├── ZedCodeEditor.swift         # Zed-style native gutter, syntax highlight & search jump
        ├── SnipasteCapture.swift       # ScreenCaptureKit freeze-screen capture & 120fps GPU overlay
        ├── HotKeyManager.swift         # Configurable global hotkeys & active CGEventTap capture
        ├── ShortcutSettingsWindow.swift # Interactive shortcut recorder & settings panel
        ├── DesktopWindow.swift         # Desktop window & Snipaste 8-tool image pin annotator
        ├── NoteEditorWindow.swift      # Zed One Dark pop-out large editor window
        ├── DiffWindow.swift            # Side-by-side inline character-level Diff window
        ├── TextPinWindow.swift         # Floating text note pin window
        └── PortalView.swift            # SwiftUI 3-in-1 Liquid Glass interface
```

---

## License

Released under the [MIT License](./LICENSE).
