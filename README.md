# DockHarbor

A native-style macOS Dock replacement for launching apps, switching windows and organizing your workspace. Supports macOS 15 and later.

**Project site (local preview):** [English](docs/index.html) · [简体中文](docs/zh-Hans/index.html) · [繁體中文](docs/zh-Hant/index.html) · [日本語](docs/ja/index.html) · [한국어](docs/ko/index.html) · [Español](docs/es/index.html).

## Features

- Fixed shortcuts separated from running windows with titles.
- Hidden running apps, a compact occasional-use app folder, and a customizable app launcher.
- Dynamic 1×1, 2×2 and 3×2 launcher folders, sorting, search and app management.
- Multi-display behavior, full-screen hover and native macOS appearance.
- English, Simplified and Traditional Chinese, Japanese, Korean and Spanish.

## Build and try

Install Xcode and select its developer tools. From the repository root:

```sh
make test
Scripts/build-app.sh release
```

The build prints the app bundle path. Open it using Finder. Quit any other Dock replacement before starting DockHarbor. Grant Accessibility in System Settings if you use window controls; other permissions are optional and described in the settings.

For repeated local development, initialize one persistent local signing identity with `Scripts/setup-local-signing.sh` before building. DockHarbor has its own bundle identifier and may need its own initial macOS permission grants. For distribution, `Scripts/package.sh` requires a Developer ID; notarization requires independent Apple credentials.

The system Dock can be restored via DockHarbor settings or `make restore-dock`. Local preview of the website: `make docs` (port 4321).

## License and origins

MIT. DockHarbor is an independent derivative of Eskele by Hossain Alhaidari. See [LICENSE](LICENSE), [NOTICE.md](NOTICE.md) and the [historical upstream architecture](ARCHITECTURE.md) for provenance.

The initial release is being prepared for review. The repository and public download are not yet available.
