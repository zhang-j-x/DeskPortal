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

Download the latest **`DeskPortal-v1.2.0-macOS-arm64.dmg`** from [GitHub Releases](https://github.com/zhang-j-x/DeskPortal/releases/latest), open the DMG, and drag `DeskPortal.app` into your `Applications` folder.

> Since this build is ad-hoc signed, if macOS Gatekeeper warns on first launch, click **Open Anyway** in *System Settings → Privacy & Security* or run `xattr -cr /Applications/DeskPortal.app`.

---

## Features

### 1. Desktop Folder Portal (Keep iCloud Desktop Clean)
- **True Desktop Layer Pinning**: Sits natively above your wallpaper and strictly beneath normal app windows. One-click toggle for **Float on Top** and **Lock Position & Size**.
- **Isolated Local Workspace**: Maps to `~/LocalDesk` by default (outside iCloud Desktop sync) with **multi-tab subfolder workspaces** (`default` + custom tabs mapped to `~/LocalDesk/<name>`, bi-directionally synced with Finder).
- **Effortless Drag & Drop**: Drag files in (move by default, hold `Option` to copy), drag files out to any app, or drop files directly onto another tab chip.
- **Fast Async Search & Filtering**: Instant current-folder or debounced off-main-thread cross-tab search, file-type category pills, multi-column sorting, list/grid views, pinned files, Quick Look (`Space`), and native context menus.

### 2. Zed-Style Text/JSON Editor & Side-by-Side Diff
- **Paste-to-Note & Drag-to-Open Files**: Press `Ctrl + V` (or click paste) in Editor mode to auto-create a persisted note; drop `.json`, `.yml`, `.log`, `.md`, or `.txt` files directly into the editor to inspect/edit and write back to the original file or save as new.
- **Zed-Inspired Code Experience**: Crisp line-number gutter (active line highlight), live syntax highlighting (JSON/YAML keys, strings, numbers, booleans, comments), full `⌘Z/⌘C/⌘V/⌘A` shortcuts, and one-click **Pretty-print / Minify JSON**.
- **Live Search Highlight & Jump**: Highlights all matches in yellow and the active match in orange with smooth scroll-to-match & native find indicator, plus `↑/↓`, Enter jump, Replace, and Replace All.
- **Pop-Out Editor & Char-Level Diff**: Double-click any note tab to pop out a Zed One Dark large editor; click **`Diff`** for a side-by-side comparison window with **inline character-level diff highlights (green additions / red deletions)**, "Changes only" filter, and one-click **Format Both JSON**.

### 3. Global Clipboard & Quick Notes
- **Privacy-Aware Auto-Capture**: Press `Ctrl + V` (or `⌘V` in Clipboard tab) to store snippets or screenshots; optional ⚡ auto-capture automatically ignores concealed/transient entries from password managers (1Password, Keychain, Bitwarden).
- **Organize & Export**: Click to copy back, pin important items, clear unpinned or all items, rename-save into any workspace folder tab, or pin any text snippet onto your screen as a floating note.

### 4. Snipaste-Grade Screenshot, Pinning, Annotation & Offline OCR
- **Single-Drag Region Capture**: Hold **`Option + Left Click`** and drag directly from your cursor to capture on release (also supports **`Option + A`** interactive region/window capture).
- **Multi-Image Compare Pinning**: Open multiple borderless floating image pins simultaneously—aspect-ratio scroll-wheel zoom, free dragging, and **55% ghost opacity** overlay comparison.
- **Built-in Annotation & Offline OCR**: Draw **rectangles, arrows, and mosaic blur** composited into crisp PNGs; local offline Chinese & English OCR powered by Apple Vision.

### 5. Liquid Glass UI, Bilingual Support & Native Integration
- 4 built-in frosted glass themes (**Midnight / Adaptive / Glacier / Minimal**) plus opacity presets.
- Live **English / 简体中文** language switching (Follow System / English / Simplified Chinese) with zero restart required.
- Menu bar utility with native **Launch at Login** (`SMAppService`).

---

## Keyboard Shortcuts

| Shortcut | Action |
| :--- | :--- |
| `Option + D` | Globally summon DeskPortal to front / press again (or `Esc`) to return to desktop layer |
| `Option + Left Drag` | Single-drag region screenshot from cursor position and auto-pin |
| `Option + A` | Interactive region / window screenshot |
| `Ctrl + V` | Auto-create a text note in Editor mode, or paste into Clipboard tab |
| `⌘V` | Paste clipboard as file in Files, add entry in Clipboard, or paste text in Editor |
| `⌘F` | Focus search bar / toggle Find & Replace |
| `↑ / ↓` / `Enter` / `Space` | Navigate / Open / Quick Look preview |
| `⌘⌫` | Move selected items to Trash |

---

## Requirements & Build

- **OS**: macOS 13.0+ (Apple Silicon native)
- **Toolchain**: Swift 5.9+ (Xcode or Command Line Tools)

```bash
# Clone the repository
git clone https://github.com/zhang-j-x/DeskPortal.git
cd DeskPortal

# Build app bundle to dist/DeskPortal.app
./scripts/build_app.sh

# Build, install to /Applications/DeskPortal.app, and launch
./scripts/build_app.sh --install
```

---

## Project Structure

```text
DeskPortal/
├── Package.swift                 # Swift Package Manager manifest (zero external deps)
├── README.md                     # Chinese documentation
├── README_EN.md                  # English documentation
├── LICENSE                       # MIT License
├── scripts/
│   └── build_app.sh              # Build, bundle .app, and optional install script
├── docs/images/                  # Clean zero-privacy bilingual preview images
├── Resources/
│   ├── AppIcon_1024.png          # 1024px source icon
│   └── AppIcon.icns              # macOS multi-resolution iconset
└── Sources/
    └── DeskPortal/
        ├── AppMain.swift         # Entry point, menu bar, Edit shortcuts & launch-at-login
        ├── L10n.swift            # Live English/Chinese localization engine
        ├── Models.swift          # Config, categories, sorting, themes & icon cache
        ├── FolderStore.swift     # Directory watcher, async cross-tab search & file ops
        ├── ClipboardStore.swift  # Clipboard persistence, privacy filter & Vision OCR
        ├── EditorStore.swift     # Note persistence, file write-back, JSON & Diff engine
        ├── ZedCodeEditor.swift   # Zed-style native gutter, syntax highlight & search jump
        ├── DesktopWindow.swift   # Desktop window, image pin/annotator, editor & Diff window
        ├── HotKeyManager.swift   # Global hotkeys & Option+Left-Drag capture
        └── PortalView.swift      # SwiftUI 3-in-1 Liquid Glass interface
```

---

## License

Released under the [MIT License](./LICENSE).
