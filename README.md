<p align="center">
  <img src="docs/assets/icon.png" width="96" height="96" alt="DockHarbor icon">
</p>

<h1 align="center">DockHarbor</h1>

<p align="center">
  <strong>A native-style open-source macOS Dock replacement for launching apps, switching windows, and organizing multi-display workspaces.</strong>
</p>

<p align="center">
  macOS 15+ · Swift 6 · MIT License · 6 Languages
</p>

<p align="center">
  <strong>Project Homepage:</strong>
  <a href="https://thr1345833940-bot.github.io/DockHarbor/">English</a> ·
  <a href="https://thr1345833940-bot.github.io/DockHarbor/zh-Hans/">简体中文</a> ·
  <a href="https://thr1345833940-bot.github.io/DockHarbor/zh-Hant/">繁體中文</a> ·
  <a href="https://thr1345833940-bot.github.io/DockHarbor/ja/">日本語</a> ·
  <a href="https://thr1345833940-bot.github.io/DockHarbor/ko/">한국어</a> ·
  <a href="https://thr1345833940-bot.github.io/DockHarbor/es/">Español</a>
</p>

---

## Features

- **Pinned shortcuts, titled windows & Hidden Apps drawer** — Keep pinned launchers separated from titled running windows with a clear three-tier active/running/attention hierarchy, tuck hidden running apps (`⌘H`) into a trailing `2×2` frosted **Hidden Apps** drawer (opening an adaptive icon-grid panel with hover quit and Show All), and drag to swap Hidden Apps and Trash within the trailing zone.
- **Automatic Launcher Desktop, dynamic folders & Toolbox** — Automatically gathers installed applications into a neutral macOS HUD panel with a customizable desktop grid (`6` / `7` / `8`-column density tiers), `1×1`, `2×1`, and `2×2` frosted-glass folders (with direct-launch slots and adaptive `2×2` / `3×3` previews), optional no-card `2×2` large app icons, 4-mode auto-arrange with Undo, gap-tolerant 2D drag-and-drop, global panel Pin across all tabs, fast search (including pinyin & initials), a unified `···` menu (`⌘,` for Settings), a compact bottom Sleep + Power menu, and an integrated **Toolbox** (Control Center-style native switches and a local CLI runner; see [TOOLBOX.md](TOOLBOX.md)).
- **Per-display settings (physical & Splits virtual screens)** — Configure every physical monitor and [Splits](https://github.com/thr1345833940-bot/Splits) virtual screen independently: show or hide the bar per display, or override edge, span mode, scale, icon/label style, auto-hide, and per-display window filtering. Profiles automatically restore as monitors connect, disconnect, split, or merge.
- **Cross-display window clearance** — Automatically keeps standard application windows from intruding underneath visible, non-auto-hidden bars across every physical monitor and Splits virtual display (with drag, full-screen, and cross-display straddling protection), alongside optional macOS system Dock space reservation.
- **Native macOS craft & full localization** — Built in AppKit and SwiftUI with system appearance and custom materials, multi-row layout, keyboard navigation, global shortcuts, Shortcuts / App Intents, and 6 built-in languages (English, Simplified Chinese, Traditional Chinese, Japanese, Korean, and Spanish).
- **Safe system Dock backup & recovery** — Backs up your original `com.apple.dock` preferences before suppressing the system Dock and restores them automatically on quit or crash recovery, plus an always-available CLI rescue path (`make restore-dock`).

## Build and Try

Requires **macOS 15 or later** and **Xcode** (with developer tools selected). From the repository root:

```sh
# 1. Run the test suite
make test

# 2. (Optional, recommended for local dev) Create one persistent local signing identity
#    so macOS preserves Accessibility / Automation grants across rebuilds
Scripts/setup-local-signing.sh

# 3. Build the signed release app bundle
Scripts/build-app.sh release
```

The build prints the path to `DockHarbor.app`. Copy it to `~/Applications` or `/Applications` and launch it via Finder or `open`. Quit any other Dock replacement before starting DockHarbor.

> **Distribution packaging:** `Scripts/package.sh` requires your own Apple Developer ID (`SIGN_IDENTITY`) and notarization credentials (`NOTARY_PROFILE` or `NOTARY_KEY`). Keep signing certificates and Sparkle update keys outside the repository.

### Restoring the System Dock

Restore the macOS Dock at any time from **Settings ▸ System Dock ▸ Restore the System Dock Now**, or quit DockHarbor and restore the saved backup from a terminal:

```sh
make restore-dock
```

The offline command refuses to change preferences while DockHarbor owns the support directory. If the backup is missing or unreadable, `make reset-dock` explicitly resets visibility and reveal timings while preserving any backup file.

### Local Preview of the Multilingual Site

The static 6-language project site lives in `docs/`:

```sh
make docs
# Opens on http://localhost:4321
```

## Permissions and Privacy

DockHarbor has no analytics, telemetry, or network calls except optional Sparkle update checks when explicitly configured with a feed and public key. All macOS permissions are optional:

| Permission | Used For |
| --- | --- |
| **Accessibility** | Window listing/switching, per-display window filtering, cross-display window clearance, standard Dock badges, and right-⌘ launcher tap |
| **Screen Recording** | Live window thumbnails on hover |
| **Automation** | Asking Finder to empty the Trash, and reading playback progress from supported media players |
| **Full Disk Access** | Reading macOS Dock recent-document lists for closed apps and exact Trash item counts |

## License and Origins

Licensed under the [MIT License](LICENSE).

DockHarbor is an independent derivative of [Eskele](https://github.com/hossainalhaidari/eskele) by Hossain Alhaidari (commit `30da2c4`). It also adapts the application directory monitor from [OpenLaunchpad](https://github.com/voncoding/OpenLaunchpad) and bundles [Sparkle](https://github.com/sparkle-project/Sparkle) under MIT. See [LICENSE](LICENSE), [NOTICE.md](NOTICE.md), [ThirdParty/OpenLaunchpad-LICENSE.txt](ThirdParty/OpenLaunchpad-LICENSE.txt), and [ARCHITECTURE.md](ARCHITECTURE.md) for full provenance and notices.
