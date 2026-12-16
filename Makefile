APP_NAME := ZMeter
CONFIG ?= release
CODESIGN_IDENTITY ?= -
BIN := .build/$(CONFIG)/$(APP_NAME)
APP := .build/$(APP_NAME).app

.PHONY: all build bundle run clean

all: bundle

build:
	swift build -c $(CONFIG)

bundle: build
	@mkdir -p "$(APP)/Contents/MacOS" "$(APP)/Contents/Resources"
	cp $(BIN) "$(APP)/Contents/MacOS/$(APP_NAME)"
	cp Resources/Info.plist "$(APP)/Contents/Info.plist"
	cp Resources/AppIcon.icns "$(APP)/Contents/Resources/AppIcon.icns"
	rm -rf "$(APP)/Contents/Resources/icons"
	if [ -d Resources/icons ]; then cp -R Resources/icons "$(APP)/Contents/Resources/icons"; fi
	codesign --force --sign "$(CODESIGN_IDENTITY)" "$(APP)"
	codesign --verify --deep --strict "$(APP)"
	@echo "Bundled at $(APP)"

run: bundle
	open "$(APP)"

clean:
	rm -rf .build
