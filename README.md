# Qingzhou Files · 轻舟文件

A native Mac file manager for visual workflows: folder covers, tabs, dual panes, image editing and screen recording in one app.

[Official website](https://binpaw.cn) · [Download for Mac](https://binpaw.cn) · [GitHub releases](https://github.com/52binpaw-sys/QingzhouFiles/releases)

## Features

- **Visual folder covers:** see images inside folders at a glance, with disk-cached thumbnails and manual cover selection.
- **Tabs and dual panes:** keep folders ready and organize files side by side.
- **Preview and organization:** image zoom, favorites, tags and file operations.
- **Cloud-aware thumbnails:** explicit badges when cloud files (e.g. Synology Drive) are not downloaded yet, instead of silent blank folders.
- **E-commerce material check:** verify style folders have cover/main/detail images and consistent sizes.
- **Integrated image editing:** crop, resize, rotate, curves and color adjustments.
- **Screen recording:** main-display or selected-region recording, pause/resume and a combined MP4 export.
- **Configurable shortcuts:** file management, image editing, screenshots and recording shortcuts in one settings page.

## Download and install

Requires **Apple Silicon (M-series) and macOS 13 or later**. Download the DMG from the website or GitHub releases, then drag the app into Applications. Current builds are not Apple Developer ID signed or notarized; see the installation guide on the website before first launch.

All features are free. Sidebar store and sponsored promotions help support development.

## Open source / 开源

Qingzhou Files is open source under the [MIT License](LICENSE). Source code lives in this repository; contributions are welcome — see [CONTRIBUTING.md](CONTRIBUTING.md).

轻舟文件已按 MIT 许可证开源，源码就在本仓库，欢迎提 Issue 和 Pull Request 一起开发。

Build from source (macOS 13+, Command Line Tools):

```bash
./build.command --build-only
```

## Important notes

- Replacing an original image asks for confirmation and does **not** retain an original-file backup.
- Batch exports create a new folder and do not replace originals.
- The names "Qingzhou Files" / "轻舟文件" / "BINPAW" and the app icon are not covered by the MIT license; forks should use a different name and icon.

## Help and feedback

Please describe your macOS version, app version, steps to reproduce and expected behavior when reporting an issue. Remove private filenames or account details from screenshots.
