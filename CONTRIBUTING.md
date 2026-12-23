# Contributing / 参与开发

欢迎一起开发轻舟文件。Issues 和 Pull Requests 都欢迎，中英文都可以。

## Build / 编译

Requirements: macOS 13+, Apple Command Line Tools (`xcode-select --install`).

```bash
./build.command --build-only   # compile only
./build.command                # compile and launch
```

The script compiles the Swift sources with `swiftc` (no Xcode project needed)
and ad-hoc signs the resulting `轻舟文件.app`. First build may take a few minutes.

## Layout / 代码结构

- `FolderDesk.swift` — main app: panes, tabs, thumbnails, folder covers, settings
- `PictureEditor.swift` — integrated image editor
- `ScreenRecorder.swift` — screen recording
- `Shortcuts.swift` — configurable shortcuts
- `DeskWindows.swift` — window management helpers
- `Localizations/` — UI strings (zh-Hans, en, de, es, fr, ja)
- `Assets/` — bundled resources

## Notes for forks / Fork 说明

- `Assets/OwnerSettings.plist` (maintainer password hash), payment/store QR
  images and the app icon are not included in this repository. The build
  script skips missing assets, so a fresh clone still compiles; the sidebar
  promotion and owner-password features simply stay in their default state.
- The names "Qingzhou Files" / "轻舟文件" / "BINPAW" and the icon are not
  covered by the MIT license. Please rename your fork.

## Pull requests

- Keep changes focused; describe what changed and how you tested it on macOS.
- Do not commit personal files, credentials, or absolute paths from your machine.
