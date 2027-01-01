.PHONY: build app run stop test restore-dock reset-dock package update-key clean docs

build:
	swift build

SWIFT_TEST_FLAGS ?= --no-parallel

test:
	@BIN=$$(swift build --show-bin-path) && DOCKHARBOR_TEST_EXECUTABLE="$$BIN/DockHarbor" swift test $(SWIFT_TEST_FLAGS)

app:
	@Scripts/build-app.sh release

run: stop
	@APP=$$(Scripts/build-app.sh release) && open "$$APP" && echo "launched $$APP"

stop:
	@swift run -c release DockHarbor --stop-running

# Signed, notarised DMG. Needs SIGN_IDENTITY (and NOTARY_PROFILE or NOTARY_KEY to notarise).
# Distribution packaging is run locally with the credentials described in Scripts/package.sh.
package:
	@Scripts/package.sh

# One-time: the key pair Sparkle signs releases with. Writes the public half into Info.plist and
# keeps the private half in your login Keychain.
update-key:
	@Scripts/update-key.sh

# Rescue path: puts the system Dock back without launching the UI.
restore-dock:
	@swift run -c release DockHarbor --restore-dock

# Explicit visibility reset; existing backup is preserved.
reset-dock:
	@swift run -c release DockHarbor --reset-dock

clean:
	rm -rf .build

# Local preview of the static multilingual website.
docs:
	python3 -m http.server 4321 --directory docs
