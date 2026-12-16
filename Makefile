APP_NAME := ZMeter
CONFIG ?= release
BIN := .build/$(CONFIG)/$(APP_NAME)
APP := .build/$(APP_NAME).app

.PHONY: all build bundle run clean lint format format-check install-hooks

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
	codesign --force --sign - "$(APP)" 2>/dev/null || true
	@echo "Bundled at $(APP)"

run: bundle
	open "$(APP)"

clean:
	rm -rf .build

format:
	swiftformat Sources Tests

format-check:
	swiftformat --lint -- Sources Tests

lint:
	swiftlint lint --strict --baseline .swiftlint-baseline.json

install-hooks:
	pre-commit install
