<p align="center">
  <img src="Resources/AppIcon_1024.png" width="128" height="128" alt="DeskPortal Icon" />
</p>

<h1 align="center">DeskPortal</h1>

<p align="center">
  一款原生轻量、零第三方依赖的 macOS 三合一桌面效率工作台：<br/>
  <strong>桌面文件夹映射门户 · Zed 风格文本/JSON 编辑器与 Diff 对比 · 全局剪贴板与贴图截屏 OCR</strong>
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

### 1. 文件管理（桌面文件夹映射门户 · 隔离 iCloud 同步 · 多分组 Tab）
![DeskPortal 文件管理预览](docs/images/portal-preview.png)

### 2. 文本编辑（Zed 风格代码/JSON 编辑器 · 搜索高亮跳转 · 双草稿字符级 Diff）
![DeskPortal 文本编辑与 Diff 对比预览](docs/images/editor-diff-preview.png)

### 3. 全局剪贴板（自动收集 · 贴图标注 · 悬浮便签 · 本地离线 OCR）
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
- **高效检索与一键复制路径**：支持当前目录 / 跨 Tab 全局异步搜索、按类型一键筛选（文件夹 / 文档 / 图片 / 音视频 / 压缩包 / 代码 / 其他）、多维排序、列表/网格视图切换、文件置顶、空格键 Quick Look 预览，并在**顶部路径栏、列表行悬停、Tab/文件右键菜单与底部栏**全面支持一键复制文件/目录完整路径。

### 2. Zed 风格文本/JSON 编辑器与双草稿 Diff 对比
- **打开已有文件 & 粘贴自动建草稿**：支持点击文件夹按钮、文件管理右键「在文本编辑器中打开」或从 Finder 拖入 `.json` / `.yml` / `.log` / `.md` / `.txt` 等本地文件（内置二进制文件防护与并发修改冲突检测，支持一键安全回写原文件）；按 `Ctrl + V` 自动从剪贴板生成持久化草稿；多文件时可通过顶部 **`⌄` 下拉列表**一键跳转。
- **Zed 风格代码体验**：左侧等宽行号栏（高亮当前行）+ 实时语法高亮（JSON/YAML 键名、字符串、数字、布尔值、注释）+ 完整 `⌘Z/⌘C/⌘V/⌘A` 快捷键 + 一键 **格式化 JSON / 压缩 JSON**。
- **搜索高亮与跳转替换**：编辑器内黄色高亮所有匹配词、橙色高亮当前命中并自动滚屏定位，支持 `↑/↓` 与回车跳转、单条替换与全部替换。
- **独立大窗 & 双草稿字符级 Diff**：双击草稿标签即可弹出 Zed One Dark 独立大窗编辑；点击 **`Diff`** 打开左右分栏对比大窗，支持**行内字符级精准高亮（绿增红删）**、「仅看差异」与一键「格式化两侧 JSON 再对比」。

### 3. 全局剪贴板与速记
- **安全自动收集**：按 `Ctrl + V`（或在剪贴板 Tab 内按 `⌘V`）贴入文本、代码、链接或无损 PNG 截图；开启 ⚡ 自动收集时自动跳过密码管理器（1Password / Keychain 等）的敏感剪贴板条目。
- **便捷管理**：单击卡片即复制（图片直写无损 PNG）、支持置顶防误清、清空未置顶/清空全部、重命名并直接保存到任意工作区 Tab 目录，任意文本卡片支持一键「贴到屏幕」作为悬浮便签。

### 4. Snipaste 级冻屏截屏、全能标注与本地离线 OCR
- **丝滑冻屏截屏（`⌥A`）& 单次拖拽截屏（`⌥ + 左键拖拽`）**：基于原生 `ScreenCaptureKit` 进程内无损截取 2x Retina 画面 + GPU `CAShapeLayer` 120fps 选区，按 `⌥A` 冻屏框选松手即**原位固定贴图并弹出标注栏**，绝不误选底层文字、绝不残留旧图。
- **多图对比贴图**：支持同时打开多张独立无边框贴图窗，鼠标滚轮整数像素对齐缩放（1x/2x 屏均锐利不糊）、自由拖动并排对比、一键切换半透明叠图对比。
- **Snipaste 风格 8 大标注工具 & 离线 OCR**：支持 **方框、椭圆、实心/线框箭头、画笔、荧光笔、马赛克打码、①②③ 步骤序号气泡、透明背景文字批注**，配套 **8 色调色盘 + 3 档粗细/字号 + `⌘Z`/`⇧⌘Z` 撤销重做 + 一键清空**，合成全 Retina 高清 PNG；基于 Apple Vision 框架纯本地离线毫秒级识别中英文文字。

### 5. 自定义全局快捷键、液态玻璃外观与稳定签名
- **全局快捷键自定义（`⌘,`）**：菜单栏与窗口 `...` 菜单均可打开「快捷键设置」，支持按键录制修改截屏与一键呼出热键（含 `F1–F12`）、冲突提示与恢复默认。
- **液态玻璃与双语**：内置 4 套毛玻璃主题（**极夜深邃 / 液态磨砂 / 纯净冰川 / 极简通透**）、多档透明度调节，以及 **简体中文 / English** 实时切换（无需重启）。
- **原生集成与持久本地签名**：顶部菜单栏常驻，支持原生 **开机自动启动**（`SMAppService`），并提供 `scripts/setup_codesign.sh` 一键生成本地代码签名证书，更新重装不掉系统权限。

---

## 快捷键一览

| 快捷键 | 作用 |
| :--- | :--- |
| `Option + A`（可自定义） | Snipaste 级冻屏框选截屏，松手即原位贴图并显示标注栏（右键 / `Esc` 取消） |
| `Option + D`（可自定义） | 全局一键临时呼出面板到最前 / 再按（或 `Esc`）退回桌面底层 |
| `Option + 鼠标左键拖拽` | 从光标位置直接拖拉选区截屏并自动贴图 |
| `⌘,` | 打开全局快捷键设置面板 |
| `Ctrl + V` | 在文本编辑区粘贴自动新建草稿；在其他区域贴入「剪贴板」 |
| `⌘V` | 在文件管理中落盘为文件；在剪贴板中贴入列表；在编辑器中粘贴文本 |
| `⌘F` | 聚焦搜索框 / 展开查找替换栏 |
| `⌘Z` / `⇧⌘Z` / `⌘C` | 贴图窗口内撤销 / 重做标注 / 复制带标注高清 PNG |
| `↑ / ↓` / `Enter` / `Space` | 上下选择文件 / 打开 / Quick Look 预览 |
| `⌘⌫` | 将选中文件移入废纸篓 |

---

## 环境要求与构建

- **系统要求**：macOS 13.0+（原生支持 Apple Silicon；`ScreenCaptureKit` 进程内直截需 macOS 14.0+，13.x 自动降级）
- **开发工具**：Swift 5.9+（Xcode 或 Command Line Tools）

```bash
# 克隆仓库
git clone https://github.com/zhang-j-x/DeskPortal.git
cd DeskPortal

# （推荐，仅首次执行）创建并信任本地代码签名证书，避免后续重装掉屏幕录制/辅助功能权限
./scripts/setup_codesign.sh

# 运行核心引擎单元测试
swift test

# 仅编译打包到 dist/DeskPortal.app
./scripts/build_app.sh

# 编译、严格验签并安装到 /Applications/DeskPortal.app 且启动
./scripts/build_app.sh --install
```

---

## 项目结构

```text
DeskPortal/
├── Package.swift                       # Swift Package Manager 配置（零外部依赖）
├── README.md                           # 中文文档
├── README_EN.md                        # English Documentation
├── LICENSE                             # MIT 协议
├── scripts/
│   ├── setup_codesign.sh               # 一键创建并信任本地代码签名证书
│   └── build_app.sh                    # 构建、签名校验、打包 .app 与安装脚本
├── docs/images/                        # 中英文高清零隐私演示图
├── Resources/
│   ├── AppIcon_1024.png                # 1024px 图标源文件
│   └── AppIcon.icns                    # macOS 多分辨率应用图标
├── Tests/DeskPortalCoreTests/
│   └── DeskPortalCoreTests.swift       # 核心引擎单元测试（路径校验/JSON/搜索/Diff）
└── Sources/
    ├── DeskPortalCore/
    │   └── CoreEngines.swift           # 路径安全、JSON 格式化、搜索与 Myers 字符级 Diff
    └── DeskPortal/
        ├── AppMain.swift               # 应用入口、菜单栏、Edit 快捷键与开机自启
        ├── L10n.swift                  # 中英文实时本地化引擎
        ├── Models.swift                # 配置、分类、排序、主题与图标缓存模型
        ├── FolderStore.swift           # 目录监听、跨 Tab 异步搜索与文件操作
        ├── ClipboardStore.swift        # 全局剪贴板、无损 PNG 存储、隐私过滤与 Vision OCR
        ├── EditorStore.swift           # 草稿持久化、本地文件打开/防误写与安全回写
        ├── ZedCodeEditor.swift         # Zed 风格原生行号栏、语法高亮与搜索定位编辑器
        ├── SnipasteCapture.swift       # ScreenCaptureKit 冻屏截屏与 120fps GPU 选区层
        ├── HotKeyManager.swift         # 可配置全局热键与主动 CGEventTap 截屏
        ├── ShortcutSettingsWindow.swift # 全局快捷键按键录制与设置面板
        ├── DesktopWindow.swift         # 桌面贴层窗与 Snipaste 8 工具贴图标注窗
        ├── NoteEditorWindow.swift      # Zed One Dark 独立大窗编辑器
        ├── DiffWindow.swift            # 双草稿左右分栏行内字符级 Diff 对比窗
        ├── TextPinWindow.swift         # 悬浮文本便签窗
        └── PortalView.swift            # SwiftUI 三合一液态玻璃主界面
```

---

## License

本项目基于 [MIT License](./LICENSE) 开源。
