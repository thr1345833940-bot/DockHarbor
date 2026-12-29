# DockHarbor status

Independent derivative of Eskele (base 30da2c4); see NOTICE.md. The original local project remains separate. The new repository has no remote configured. Initial preview v0.1.0 is prepared for review before GitHub publication.

## Changes

- Separate application name, Swift package, bundle identifier, storage directory, URL scheme, artwork and local signing identity. Existing DockHarbor data starts fresh; no copy of the original app's preferences or Dock backup.
- Retains native-style bar, labelled window controls, hidden apps, occasional-use folder, custom launcher desktop and the Dock/Trash recovery fixes from the local predecessor.
- Six app locales (en, zh-Hans, zh-Hant, ja, ko, es) with 472 strings, five plural keys and four macOS InfoPlist keys each. Japanese, Korean and Spanish strings were individually drafted/reviewed; Traditional Chinese was converted from Simplified Chinese and still needs native review.
- Static six-language GitHub Pages site in docs/, with locale navigation, feature descriptions, build and permission guidance, a labelled interface schematic and credit links.
- MIT and third-party attribution are included in source and distribution. Update signing and feed are disabled until independent credentials are configured. The historic upstream architecture is labelled as reference.

## Validation

- Full `make test` passed: 674 app, 26 DockPrefsKit and 13 TrashKit tests (713 total). All six localization files lint and match keys and format placeholders; plural and InfoPlist key sets match.
- Release app bundle built with Xcode using a dedicated persistent local identity. All six locales and the original license, NOTICE, OpenLaunchpad and Sparkle notices are packaged. Strict code signature verification passed; a local preview ZIP was prepared outside Git. The bundle does not contain the upstream update feed or key.
- Static site: checked internal links and page anchors in all six locales, checked all six locales at 390px and 1440px in a local headless browser with no horizontal overflow; visually reviewed the Simplified Chinese desktop and Japanese mobile layouts. The diagram is illustrative.
- Interactive macOS language/layout acceptance, permissions and window controls on the newly identified app remain to be tested; public notarized DMG has not been built.

## Next

Review the local app and docs site (run `make docs` from the project root). After explicit publication approval, create the public independent DockHarbor GitHub repository, push main, and enable Pages from main /docs. Use separate distribution credentials for any notarized release. No remote publication has been performed.

## Review fixes

- Fixed clock menu dispatch, stale badge/progress completions with per-request tokens, and medium-app path matching and broken-link replacement. Real files and live links are preserved.
- Localized power cancellation and copyright notices, added JSON filtering and deferred desktop import confirmation. Corrected the packaging comment.
- Full make test passed with 717 tests (678 app, 26 DockPrefsKit, 13 TrashKit). Release built, strict signature verified and installed at the standard local Applications path. Eskele was quit normally before launching DockHarbor. Accessibility and interactive acceptance await the user's permission grant.


## Desktop and folder refinements

- The Desktop now includes every installed application automatically. Existing folders and ordering are preserved, and newly discovered apps are appended. All Apps remains the secondary categorized and searchable view.
- Empty folders use the macOS folder icon. Folder tiles no longer show an Open Folder tile when there is no overflow. The folder context menu now explicitly offers Delete Folder, which returns its apps to the desktop without uninstalling them.
- Reset the scroll position when switching between desktop and list views. Added a layout preservation and duplicate prevention test.
- Full make test passed with 718 tests. The release bundle passed strict signature verification and was installed at the existing local application path using the persistent signing identity. Interactive appearance and permission retention still need user verification.
