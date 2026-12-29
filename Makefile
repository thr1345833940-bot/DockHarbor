.PHONY: build app run stop test restore-dock package update-key clean docs

build:
	swift build

test:
	swift test

app:
	@Scripts/build-app.sh release

run: stop
	@APP=$$(Scripts/build-app.sh release) && open "$$APP" && echo "launched $$APP"

stop:
	@pkill -x DockHarbor 2>/dev/null || true

# Signed, notarised DMG. Needs SIGN_IDENTITY (and NOTARY_PROFILE or NOTARY_KEY to notarise).
# Releases are made by .github/workflows/release.yml, not by hand; this is for trying the pipeline.
package:
	@Scripts/package.sh

# One-time: the key pair Sparkle signs releases with. Writes the public half into Info.plist and
# keeps the private half in your login Keychain.
update-key:
	@Scripts/update-key.sh

# Rescue path: puts the system Dock back without launching the UI.
restore-dock:
	@swift run -c release DockHarbor --restore-dock

clean:
	rm -rf .build

# Local preview of the static multilingual website.
docs:
	python3 -m http.server 4321 --directory docs
