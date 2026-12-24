# The app needs Xcode (SwiftUI macros); xcode-select may keep pointing at the Command Line Tools.
XCODE := DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
SWIFT := $(XCODE) swift
SCRATCH := .build/xcode
APP := .build/TSBib.app

.PHONY: test app install share

test:
	$(SWIFT) build --scratch-path $(SCRATCH) --build-tests
	$(SWIFT) test --scratch-path $(SCRATCH) --skip-build

app:
	$(SWIFT) build --scratch-path $(SCRATCH) -c release --product TSBibApp
	$(SWIFT) build --scratch-path $(SCRATCH) -c release --product tsbib
	rm -rf $(APP)
	mkdir -p $(APP)/Contents/MacOS $(APP)/Contents/Resources
	cp App/Info.plist $(APP)/Contents/
	cp App/AppIcon.icns $(APP)/Contents/Resources/
	cp "$$($(SWIFT) build --scratch-path $(SCRATCH) -c release --show-bin-path)/TSBibApp" $(APP)/Contents/MacOS/TSBib
	cp "$$($(SWIFT) build --scratch-path $(SCRATCH) -c release --show-bin-path)/tsbib" $(APP)/Contents/MacOS/tsbib-cli
	codesign --force --sign - $(APP)/Contents/MacOS/tsbib-cli
	codesign --force --sign - $(APP)

install: app
	mkdir -p ~/Applications
	rm -rf ~/Applications/TSBib.app
	cp -R $(APP) ~/Applications/

# Puts what a second Mac needs into the shared Dropbox folder (docs/SECOND-MAC.md).
SETUP := $(HOME)/Library/CloudStorage/Dropbox/TSBib/setup
share: app
	mkdir -p $(SETUP)
	rm -f $(SETUP)/TSBib.zip $(SETUP)/fulltext.sqlite
	ditto -c -k --keepParent $(APP) $(SETUP)/TSBib.zip
	$(APP)/Contents/MacOS/tsbib-cli export-fulltext $(SETUP)/fulltext.sqlite
