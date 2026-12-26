<p align="center">
  <img src="Resources/AppIcon_1024.png" width="128" height="128" alt="DeskPortal Icon" />
</p>

<h1 align="center">DeskPortal</h1>

<p align="center">
  一款原生轻量、零第三方依赖的 macOS 桌面文件夹映射门户、全局剪贴板与贴图截屏工具。<br/>
  <strong>让文件留在桌面随手可取，同时彻底告别杂乱与 iCloud 桌面同步污染。</strong>
</p>

<p align="center">
  <strong>中文</strong> · <a href="./README_EN.md">English</a>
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

## 界面预览

### 桌面文件夹映射门户（隔离 iCloud 同步 · 多分组 Tab · 液态玻璃）
![DeskPortal 桌面文件夹映射预览](docs/images/portal-preview.png)

### 全局剪贴板 · 贴图标注 · 悬浮便签 · 本地离线 OCR
![DeskPortal 剪贴板与贴图 OCR 预览](docs/images/clipboard-ocr-preview.png)

---

## 下载安装

前往 [Releases 页面](https://github.com/zhang-j-x/DeskPortal/releases/latest) 下载最新的 **`DeskPortal-v1.0.0-macOS-arm64.dmg`**，双击打开后将 `DeskPortal.app` 拖入 `Applications`（应用程序）文件夹即可使用。

> 首次打开若提示未公证，请在「系统设置 → 隐私与安全性」底部点击「仍要打开」，或执行 `xattr -cr /Applications/DeskPortal.app`。

---

## 核心特性

### 1. 桌面文件夹映射门户（告别 iCloud 桌面混乱）
- **贴合桌面底层**：默认贴在壁纸层之上、所有普通应用窗口之下，不遮挡日常工作；支持一键切换「悬浮置顶」与「锁定位置/大小」防误拖。
- **独立本地工作区**：默认映射 `~/LocalDesk`（完全避开 iCloud 桌面同步），支持多子目录 Tab 分区（默认 `default`，点击 `+` 自动创建 `~/LocalDesk/<分组名>`，并与 Finder 双向同步）。
- **跨 Tab 拖放归类**：支持文件拖入（默认移动，按住 `Option` 复制）、拖出到微信/钉钉/浏览器，也可直接拖到其他 Tab 标签上归类。
- **高效检索与整理**：支持当前目录 / 跨 Tab 全局搜索、按类型一键筛选（文件夹 / 文档 / 图片 / 音视频 / 压缩包 / 代码 / 其他）、多维排序、列表/网格视图切换、文件置顶、空格键 Quick Look 预览与完整右键菜单。

### 2. 全局剪贴板与速记
- **随时贴入**：在面板任意位置按 **`Ctrl + V`**（或在剪贴板 Tab 内按 `⌘V`）即可把文本、代码、链接或截图贴入列表；支持开启 ⚡ **全局自动收集**。
- **便捷管理**：单击卡片即复制回系统剪贴板、支持置顶防误清、支持清空未置顶/清空全部、支持搜索历史记录、支持重命名并直接保存到任意工作区 Tab 目录。
- **文字贴图**：任意文字/命令/报错记录可一键「贴到屏幕」作为独立可拖动的悬浮便签。

### 3. Snipaste 级截屏、贴图、标注与本地离线 OCR
- **单次拖拽截屏**：按住 **`Option + 鼠标左键`** 直接从当前位置拖拉选区，松手即静音完成截屏（同时支持 **`Option + A`** 唤起系统框选/整窗截屏）。
- **多图对比贴图**：支持同时打开多张独立无边框贴图窗，鼠标滚轮直接无级缩放、自由拖动并排对比、一键切换半透明叠图对比。
- **内置截图标注**：贴图窗支持直接画 **红框、箭头、马赛克打码**（支持撤销），复制或保存时自动合成高清 PNG。
- **Apple Vision 本地离线 OCR**：贴图窗、剪贴板图片或文件列表图片均可一键识别中英文文字并自动复制到剪贴板，纯本地离线、毫秒级响应。

### 4. 液态玻璃外观、双语支持与系统集成
- 内置 4 套毛玻璃主题（**极夜深邃 / 液态磨砂 / 纯净冰川 / 极简通透**）与多档透明度调节。
- 内置 **简体中文 / English** 实时语言切换（支持跟随系统或手动切换，无需重启）。
- 顶部菜单栏常驻，支持一键开启 macOS 原生 **开机自动启动**（`SMAppService`）。

---

## 快捷键一览

| 快捷键 | 作用 |
| :--- | :--- |
| `Option + D` | 全局一键临时呼出面板到最前 / 再按（或 `Esc`）退回桌面底层 |
| `Option + 鼠标左键拖拽` | 从光标位置直接拖拉选区截屏并自动贴图 |
| `Option + A` | 系统级框选 / 空格切换整窗截屏 |
| `Ctrl + V` | 在面板中快速将系统剪贴板贴入「剪贴板」Tab |
| `⌘V` | 在文件 Tab 中粘贴落盘为文件；在剪贴板 Tab 中贴入剪贴板列表 |
| `⌘F` | 聚焦搜索框 |
| `↑ / ↓` / `Enter` / `Space` | 上下选择文件 / 打开 / Quick Look 预览 |
| `⌘⌫` | 将选中文件移入废纸篓 |

---

## 环境要求与构建

- **系统要求**：macOS 13.0+（推荐 macOS 14/15/26，原生支持 Apple Silicon）
- **开发工具**：Swift 5.9+（系统安装 Xcode 或 Command Line Tools 即可）

```bash
# 克隆仓库
git clone https://github.com/zhang-j-x/DeskPortal.git
cd DeskPortal

# 仅编译打包到 dist/DeskPortal.app
./scripts/build_app.sh

# 编译并直接安装到 /Applications/DeskPortal.app 且启动
./scripts/build_app.sh --install
```

### 权限说明（截屏功能）
使用截屏与 `Option + 鼠标左键` 全局拖拽截屏时，请在 macOS **系统设置 → 隐私与安全性** 中为 `/Applications/DeskPortal.app` 开启：
1. **录屏与系统录音**：用于截取屏幕区域图像。
2. **辅助功能**：用于全局监听 `Option + 鼠标左键` 拖拽截屏。

---

## 项目结构

```text
DeskPortal/
├── Package.swift                 # Swift Package Manager 配置（零外部依赖）
├── README.md                     # 中文文档
├── README_EN.md                  # English Documentation
├── LICENSE                       # MIT 协议
├── scripts/
│   └── build_app.sh              # 一键构建、打包 .app 与安装脚本
├── Resources/
│   ├── AppIcon_1024.png          # 1024px 图标源文件
│   └── AppIcon.icns              # macOS 多分辨率应用图标
└── Sources/
    └── DeskPortal/
        ├── AppMain.swift         # 应用入口、菜单栏控制与开机自启
        ├── Models.swift          # 配置、分类规则、排序与主题模型
        ├── FolderStore.swift     # 目录监听、跨 Tab 搜索、文件与归档操作
        ├── ClipboardStore.swift  # 全局剪贴板持久化、自动收集与 Vision OCR
        ├── DesktopWindow.swift   # 桌面贴层窗口、多图贴图标注窗与文字便签窗
        ├── HotKeyManager.swift   # 全局热键与 Option+左键单次拖拽截屏
        └── PortalView.swift      # SwiftUI 液态玻璃主界面
```

---

## License

本项目基于 [MIT License](./LICENSE) 开源。
