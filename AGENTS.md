# DockHarbor development

- SwiftPM app: Sources/DockHarbor; DockPrefsKit, TrashKit, and HarborToolboxKit remain separate modules. Tests are under Tests.
- Keep all six Resources/*.lproj catalogs in sync. Run `make test` and lint Info.plist and localized files before release.
- The static multilingual project site is in docs/. Run `make docs` to preview.
- Preserve MIT notices and upstream attribution in LICENSE and NOTICE.md, including bundled licenses.
- Keep signing and update keys outside the repository. Do not reuse upstream release credentials, feeds, domain, or Homebrew tap.
- Update STATUS.md before committing. Follow the shared pre-commit handoff and secret scan.
