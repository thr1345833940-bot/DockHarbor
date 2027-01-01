# Changelog

All notable changes to DockHarbor are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [0.1.1] - Unreleased

### Fixed

- Coordinate AppKit termination replies in the modal run loop, including POSIX signal requests.
- Freeze Dock suppression and input interception during shutdown; use an independent signal queue with a bounded emergency deadline.
- Preserve the Dock backup on persistence, preferences synchronization or restart failure.
- Serialize GUI and offline rescue ownership, wait for the previous app to exit before relaunching, and expose an explicit visibility reset.
- Cover signal, modal, CLI/PTY, timeout, and backup fault scenarios with isolated regression tests.

## [0.1.0] - 2026-12-31

First milestone release of DockHarbor — a native macOS 15+ Dock replacement built with Swift 6, AppKit, and SwiftUI.

### Added

- **Taskbar & Multi-Window Management**
  - Separate pinned shortcuts and titled running window capsules with a three-tier visual hierarchy (inactive tint, hover highlight, active frosted card with centered bottom indicator pill) and softened amber attention pulse.
  - Stable per-process window identity tracking (`WindowIdentityTable`) with duplicate-title numbering, active-space raising, scroll-to-cycle switching, live hover thumbnails, and automatic per-display overflow grouping when bar space is tight.
  - Trailing 2×2 frosted **Hidden Apps** icon-grid drawer (`NSPanel`) with quick hover quit, **Show All**, right-click actions, safe-area positioning, and drag-to-swap ordering with the Trash in the trailing system group.
- **Per-Display, Splits & Cross-Display Window Clearance**
  - Independent profiles for physical monitors (hardware UUID) and Splits virtual screens (`vendorID = 0xEEEE` name keys): visibility, edge, width, scale, label style, auto-hide, and per-display window filtering.
  - Background-queue Accessibility window clearance preventing standard windows from sliding under visible bars across physical and virtual screens, while respecting active drags, full-screen Spaces, and cross-screen windows.
  - Full-screen reveal-on-hover behavior and automatic floating-level fallback to avoid overlapping full-screen overlays and IME candidate windows.
- **Launcher Desktop**
  - Automatic app discovery (`AppCatalog`, including `LSUIElement` menu-bar utilities) with Pinyin and initials search, desktop scope filters (`All`, `Favorites`, `Recent`), and three grid density tiers (`Relaxed` 6-col, `Standard` 7-col, `Compact` 8-col).
  - Explicit 2D grid coordinates with a local-displacement solver (`LauncherGridSolver`), smooth drag-and-drop reordering, `1×1` / `2×1` / `2×2` frosted folders with in-place One UI-style popup expansion, optional `2×2` large app icons, and one-click auto-arrange with Undo.
  - Unified launcher chrome featuring a global **Pin** button across Desktop / All Apps / Toolbox, unified `···` menu, and single-row footer with Applications count and Sleep / Power menu.
- **Integrated Toolbox (`HarborToolboxKit`)**
  - On-demand native tool catalog rendered as a macOS Control Center-style Bento grid (`1×1`, `2×1`, `2×2` cards) with **Edit Layout** drag reordering, **`+ Add Tool`** picker, and optional per-tool global shortcuts.
  - Built-in **Keyboard Cleaning Lock** (temporary mouse-unlockable input lock with sleep/screen-lock/timeout safeguards) and **Discrete Scroll Reversal** (reverses line-based wheel events without affecting trackpad gestures).
  - Local CLI runner supporting `oneshot`, `service`, and `pty` modes, one-JSON-per-tool hot reload, parameter forms (including `$CLIPBOARD`), in-memory ring logs, readiness matching, failure backoff, and clean process-group shutdown.
- **Built-In App Uninstaller & Safe System Dock Recovery**
  - Native app uninstaller scanning `~/Library` related locations with conservative defaults (Group Containers and fuzzy matches unchecked by default) and a three-tier safe Trash pipeline (`FileManager.trashItem` → `NSWorkspace.recycle` → Finder AppleEvent with Touch ID / admin authorization).
  - Automatic system Dock preference backup and crash-safe restoration, plus standalone `make restore-dock` CLI rescue.
- **Localization & Preferences**
  - Full 6-language localization (`en`, `zh-Hans`, `zh-Hant`, `ja`, `ko`, `es`) with automated key-parity and lint checks.
  - Reorganized 7-pane native Preferences window covering Appearance & Layout, Bar Contents, Windows & Interaction, Displays & Full Screen, Launcher, Toolbox, and General & System.

### Changed

- Retired the legacy Medium Apps dock group via a one-time Layout v2 migration while preserving on-disk files and allowing users to pin folders manually as regular shortcuts.
- Decoupled Accessibility window polling, full-screen detection, and badge/progress watchers from the main thread with idle zero-polling when unused.
