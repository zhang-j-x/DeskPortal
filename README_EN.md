<p align="center">
  <img src="Resources/AppIcon_1024.png" width="128" height="128" alt="DeskPortal Icon" />
</p>

<h1 align="center">DeskPortal</h1>

<p align="center">
  A lightweight, zero-dependency native macOS desktop folder portal, global clipboard manager, and Snipaste-style screenshot &amp; OCR utility.<br/>
  <strong>Keep files effortlessly accessible right on your desktop without cluttering your macOS Desktop or polluting iCloud Drive sync.</strong>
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

### Desktop Folder Portal (iCloud-Free · Multi-Tab · Liquid Glass)
![DeskPortal Folder Portal Preview](docs/images/portal-preview-en.png)

### Global Clipboard · Pinned Screenshot Annotation · Text Notes · Offline OCR
![DeskPortal Clipboard & OCR Preview](docs/images/clipboard-ocr-preview-en.png)

---

## Download & Install

Download the latest **`DeskPortal-v1.0.0-macOS-arm64.dmg`** from [GitHub Releases](https://github.com/zhang-j-x/DeskPortal/releases/latest), open the DMG, and drag `DeskPortal.app` into your `Applications` folder.

> Since this build is ad-hoc signed, if macOS Gatekeeper warns on first launch, click **Open Anyway** in *System Settings → Privacy & Security* or run `xattr -cr /Applications/DeskPortal.app`.

---

## Features

### 1. Desktop Folder Portal (Keep iCloud Desktop Clean)
- **True Desktop Layer Pinning**: Sits natively above your wallpaper and strictly beneath normal app windows. One-click toggle for **Float on Top** and **Lock Position & Size**.
- **Isolated Local Workspace**: Maps to `~/LocalDesk` by default (outside iCloud Desktop sync) with built-in **multi-tab subfolder workspaces** (`default` + custom tabs mapped to `~/LocalDesk/<name>`, bi-directionally synced with Finder).
- **Effortless Drag & Drop**: Drag files in (move by default, hold `Option` to copy), drag files out to any app, or drop files directly onto another tab chip to organize.
- **Fast Search & Filtering**: Instant current-folder or cross-tab global search, file-type category pills, multi-column sorting, list/grid views, pinned files, Quick Look (`Space`), and native context menus.

### 2. Global Clipboard & Quick Notes
- **Instant Paste Capture**: Press **`Ctrl + V`** anywhere inside DeskPortal (or `⌘V` in the Clipboard tab) to store text, code snippets, URLs, or screenshots; optional ⚡ **Auto-Capture** monitors global copies automatically.
- **Organize & Export**: Click any card to copy back, pin important snippets to protect them from clearing, clear unpinned or all items, search history, and rename-save directly into any workspace tab folder.
- **Floating Text Pins**: Pin any text snippet or error log onto your screen as a draggable floating note.

### 3. Snipaste-Grade Screenshot, Pinning, Annotation & Offline OCR
- **Single-Drag Region Capture**: Hold **`Option + Left Click`** and drag directly from your cursor to capture on mouse release (also supports **`Option + A`** for macOS interactive region/window capture).
- **Multi-Image Compare Pinning**: Open multiple borderless floating image pins simultaneously—scroll wheel to resize smoothly, drag freely across spaces, and toggle **55% ghost opacity** for pixel overlay comparison.
- **Built-in Image Annotation**: Draw **rectangles, arrows, and mosaic blur** directly on pinned screenshots (with undo), composited into crisp PNGs on copy or save.
- **Offline OCR (Apple Vision)**: One-click local offline Chinese & English text extraction directly from pinned screenshots, clipboard cards, or image files.

### 4. Liquid Glass UI, Bilingual Support & Native Integration
- 4 built-in frosted glass themes (**Midnight / Adaptive / Glacier / Minimal**) plus opacity presets.
- Built-in **English / 简体中文** live language switching (Follow System / English / Simplified Chinese) with zero restart required.
- Menu bar utility with native **Launch at Login** (`SMAppService`).

---

## Keyboard Shortcuts

| Shortcut | Action |
| :--- | :--- |
| `Option + D` | Globally summon DeskPortal to front / press again (or `Esc`) to return to desktop layer |
| `Option + Left Drag` | Single-drag region screenshot from cursor position and auto-pin |
| `Option + A` | Interactive region / window screenshot |
| `Ctrl + V` | Paste current system clipboard into the Clipboard tab |
| `⌘V` | Paste clipboard as file in Folder tabs, or add entry in Clipboard tab |
| `⌘F` | Focus search bar |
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

### macOS Permissions (for Screenshots)
To use screen capture and `Option + Left Drag` globally, enable `/Applications/DeskPortal.app` under **System Settings → Privacy & Security**:
1. **Screen & System Audio Recording** (required for capturing screen pixels).
2. **Accessibility** (required for global `Option + Left Drag` detection).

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
├── Resources/
│   ├── AppIcon_1024.png          # 1024px source icon
│   └── AppIcon.icns              # macOS multi-resolution iconset
└── Sources/
    └── DeskPortal/
        ├── AppMain.swift         # Entry point, menu bar & launch-at-login
        ├── Models.swift          # Config, categories, sorting & theme models
        ├── FolderStore.swift     # Directory watcher, cross-tab search & file ops
        ├── ClipboardStore.swift  # Clipboard persistence, auto-capture & Vision OCR
        ├── DesktopWindow.swift   # Desktop-level window, image pin/annotator & text pins
        ├── HotKeyManager.swift   # Global hotkeys & Option+Left-Drag capture
        └── PortalView.swift      # SwiftUI Liquid Glass interface
```

---

## License

Released under the [MIT License](./LICENSE).
