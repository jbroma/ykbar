APP = build/$(BUNDLE).app
IDENTITIES := $(shell security find-identity -p codesigning -v)
SIGN ?= $(or $(shell echo '$(IDENTITIES)' | grep -o '"Developer ID Application[^"]*"' | head -1 | tr -d '"'),$(shell echo '$(IDENTITIES)' | grep -o '"Apple Development[^"]*"' | head -1 | tr -d '"'),-)
TIMESTAMP := $(if $(filter -,$(SIGN)),--timestamp=none,--timestamp)
CODESIGN := codesign --force --options runtime $(TIMESTAMP) --sign "$(SIGN)"
VERSION := $(shell /usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Support/Info.plist)
ZIP := build/YKBar-$(VERSION).zip
# Optional notarytool keychain profile (e.g. `make release NOTARY=ykbar`).
NOTARY ?=

BUNDLE := YKBarDev
NAME := YKBar Dev
ID := dev.ykbar.dev
production install release: BUNDLE := YKBar
production install release: NAME := YKBar
production install release: ID := dev.ykbar

.PHONY: app production icon run test install uninstall release clean

define bundle
	swift build -c release
	rm -rf $(APP)
	mkdir -p $(APP)/Contents/MacOS $(APP)/Contents/Resources
	cp .build/release/ykbar $(APP)/Contents/MacOS/
	cp Support/Info.plist $(APP)/Contents/
	/usr/libexec/PlistBuddy -c 'Set :CFBundleIdentifier $(ID)' -c 'Set :CFBundleName $(NAME)' -c 'Set :CFBundleDisplayName $(NAME)' $(APP)/Contents/Info.plist
	cp Support/AppIcon.icns $(APP)/Contents/Resources/
	$(CODESIGN) --entitlements Support/YKBar.entitlements $(APP)
endef

app:
	$(bundle)

production:
	$(bundle)

icon:
	swift Support/icon/render.swift

run: app
	-pkill -x ykbar 2>/dev/null || true
	open -n $(APP)

test:
	swift test

install: production
	-pkill -x ykbar 2>/dev/null || true
	rm -rf /Applications/YKBar.app
	cp -R $(APP) /Applications/
	open /Applications/YKBar.app

uninstall:
	-pkill -x ykbar 2>/dev/null || true
	rm -rf /Applications/YKBar.app

release: production
	test -z "$$(git status --porcelain)"
	if [ -n "$(NOTARY)" ]; then \
		ditto -c -k --keepParent $(APP) build/notarize.zip; \
		xcrun notarytool submit build/notarize.zip --keychain-profile "$(NOTARY)" --wait; \
		xcrun stapler staple $(APP); \
	fi
	ditto -c -k --keepParent --norsrc --noextattr --noacl $(APP) $(ZIP)
	git tag -s v$(VERSION) -m "v$(VERSION)"
	git push origin v$(VERSION)
	gh release create v$(VERSION) $(ZIP) --verify-tag --title "v$(VERSION)" --generate-notes
	@echo "Nix SRI hash: $$(nix hash file --type sha256 --sri $(ZIP) 2>/dev/null || shasum -a 256 $(ZIP))"

clean:
	rm -rf .build build
