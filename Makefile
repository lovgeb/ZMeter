APP_NAME := ZMeter
WIDGET_NAME := ZMeterWidget
CONFIG ?= release
XCODE_CONFIG ?= Release
CODESIGN_IDENTITY ?= -
DEVELOPMENT_TEAM ?=
BIN := .build/$(CONFIG)/$(APP_NAME)
APP := .build/$(APP_NAME).app
XCODE_DERIVED := .build/xcode
ZIP := .build/$(APP_NAME).app.zip
CHECKSUMS := .build/SHA256SUMS.txt

.PHONY: all build bundle xcodeproj bundle-widget dist checksum run clean lint format format-check install-hooks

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

xcodeproj:
	xcodegen generate --spec project.yml

bundle-widget: xcodeproj
	@rm -rf "$(XCODE_DERIVED)" "$(APP)"
	xcodebuild \
		-project "$(APP_NAME).xcodeproj" \
		-scheme "$(APP_NAME)" \
		-configuration "$(XCODE_CONFIG)" \
		-derivedDataPath "$(XCODE_DERIVED)" \
		CODE_SIGN_IDENTITY="$(CODESIGN_IDENTITY)" \
		DEVELOPMENT_TEAM="$(DEVELOPMENT_TEAM)" \
		build
	@mkdir -p .build
	cp -R "$(XCODE_DERIVED)/Build/Products/$(XCODE_CONFIG)/$(APP_NAME).app" "$(APP)"
	@test -d "$(APP)/Contents/PlugIns/$(WIDGET_NAME).appex" || { \
		echo "Missing $(APP)/Contents/PlugIns/$(WIDGET_NAME).appex" >&2; exit 1; \
	}
	codesign --verify --deep --strict "$(APP)"
	@echo "Bundled with WidgetKit extension at $(APP)"

dist: bundle
	rm -f "$(ZIP)"
	ditto -c -k --sequesterRsrc --keepParent "$(APP)" "$(ZIP)"
	@echo "Packaged at $(ZIP)"

checksum:
	@test -f "$(ZIP)" || { echo "Missing $(ZIP); run 'make dist' first." >&2; exit 1; }
	cd .build && shasum -a 256 "$(APP_NAME).app.zip" > SHA256SUMS.txt
	@echo "Checksums written to $(CHECKSUMS)"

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
