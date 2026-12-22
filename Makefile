APP_NAME := ZMeter
CLI_NAME := zmeter
WIDGET_NAME := ZMeterWidget
CONFIG ?= release
XCODE_CONFIG ?= Release
CODESIGN_IDENTITY ?= -
DEVELOPMENT_TEAM ?=
BUNDLE_ENTITLEMENTS := Resources/ZMeter-Bundle.entitlements
CODESIGN_FLAGS := --force --options runtime
ifneq (,$(findstring Developer ID,$(CODESIGN_IDENTITY)))
CODESIGN_FLAGS += --timestamp
endif
BIN := .build/$(CONFIG)/$(APP_NAME)
CLI_BIN := .build/$(CONFIG)/zmeter-cli
APP := .build/$(APP_NAME).app
XCODE_DERIVED := .build/xcode
ZIP := .build/$(APP_NAME).app.zip
CHECKSUMS := .build/SHA256SUMS.txt
CLI_INSTALL_DIR ?= /usr/local/bin
BASE_REF ?=

.PHONY: all build test bundle install-cli xcodeproj bundle-widget dist checksum run clean lint lint-baseline lint-baseline-check lint-baseline-ratchet format format-check install-hooks

all: bundle

build:
	swift build -c $(CONFIG)

test:
	swift test

bundle: build
	@rm -rf "$(APP)"
	@mkdir -p "$(APP)/Contents/MacOS" "$(APP)/Contents/Helpers" "$(APP)/Contents/Resources"
	cp $(BIN) "$(APP)/Contents/MacOS/$(APP_NAME)"
	cp $(CLI_BIN) "$(APP)/Contents/Helpers/$(CLI_NAME)"
	cp Resources/Info.plist "$(APP)/Contents/Info.plist"
	cp Resources/AppIcon.icns "$(APP)/Contents/Resources/AppIcon.icns"
	rm -rf "$(APP)/Contents/Resources/icons"
	if [ -d Resources/icons ]; then cp -R Resources/icons "$(APP)/Contents/Resources/icons"; fi
	codesign $(CODESIGN_FLAGS) --sign "$(CODESIGN_IDENTITY)" "$(APP)/Contents/Helpers/$(CLI_NAME)"
	@set -e; \
	TEAM="$(DEVELOPMENT_TEAM)"; \
	if [ -z "$$TEAM" ] && [ -n "$(CODESIGN_IDENTITY)" ] && [ "$(CODESIGN_IDENTITY)" != "-" ]; then \
		TEAM=$$(security find-certificate -c "$(CODESIGN_IDENTITY)" -p 2>/dev/null | openssl x509 -noout -subject 2>/dev/null | sed -nE 's/.*OU=([A-Z0-9]+).*/\1/p'); \
	fi; \
	if [ -n "$$TEAM" ]; then \
		APP_GROUP="$$TEAM.com.zmeter.menubar"; \
	else \
		APP_GROUP="group.com.zmeter.menubar"; \
	fi; \
	RESOLVED_ENTITLEMENTS="$$(mktemp .build/ZMeter-Bundle.entitlements.XXXXXX)"; \
	trap 'rm -f "$$RESOLVED_ENTITLEMENTS"' EXIT; \
	sed "s|group\.com\.zmeter\.menubar|$$APP_GROUP|g" "$(BUNDLE_ENTITLEMENTS)" > "$$RESOLVED_ENTITLEMENTS"; \
	codesign $(CODESIGN_FLAGS) --entitlements "$$RESOLVED_ENTITLEMENTS" --sign "$(CODESIGN_IDENTITY)" "$(APP)"; \
	codesign --verify --deep --strict "$(APP)"; \
	codesign -dv --verbose=4 "$(APP)/Contents/Helpers/$(CLI_NAME)" 2>&1 | grep -iq "flags=.*runtime" || { echo "Error: Hardened Runtime flag missing on $(APP)/Contents/Helpers/$(CLI_NAME)" >&2; exit 1; }; \
	codesign -dv --verbose=4 "$(APP)" 2>&1 | grep -iq "flags=.*runtime" || { echo "Error: Hardened Runtime flag missing on $(APP)" >&2; exit 1; }; \
	codesign -d --entitlements :- "$(APP)" 2>/dev/null | grep -Fq "$$APP_GROUP" || { echo "Error: App Group entitlement ($$APP_GROUP) missing on $(APP)" >&2; exit 1; }
	@echo "Bundled at $(APP)"

install-cli: bundle
	@set -e; \
	SRC="$(CURDIR)/$(APP)/Contents/Helpers/$(CLI_NAME)"; \
	TARGET_DIR="$(CLI_INSTALL_DIR)"; \
	if [ ! -d "$$TARGET_DIR" ]; then \
		mkdir -p "$$TARGET_DIR" 2>/dev/null || TARGET_DIR="$(HOME)/.local/bin"; \
	elif [ ! -w "$$TARGET_DIR" ]; then \
		TARGET_DIR="$(HOME)/.local/bin"; \
	fi; \
	mkdir -p "$$TARGET_DIR"; \
	ln -sfn "$$SRC" "$$TARGET_DIR/$(CLI_NAME)"; \
	echo "Installed $(CLI_NAME) symlink at $$TARGET_DIR/$(CLI_NAME) -> $$SRC"

xcodeproj:
	xcodegen generate --spec project.yml

bundle-widget: xcodeproj
	@set -e; \
	IDENTITY="$(CODESIGN_IDENTITY)"; \
	TEAM="$(DEVELOPMENT_TEAM)"; \
	if [ -z "$$IDENTITY" ] || [ "$$IDENTITY" = "-" ]; then \
		IDENTITY=$$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development:/ {print $$2; exit}'); \
	fi; \
	if [ -z "$$TEAM" ] && [ -n "$$IDENTITY" ] && [ "$$IDENTITY" != "-" ]; then \
		TEAM=$$(security find-certificate -c "$$IDENTITY" -p 2>/dev/null | openssl x509 -noout -subject 2>/dev/null | sed -nE 's/.*OU=([A-Z0-9]+).*/\1/p'); \
	fi; \
	if [ -z "$$IDENTITY" ] || [ "$$IDENTITY" = "-" ] || [ -z "$$TEAM" ]; then \
		echo "Error: macOS WidgetKit App Groups require an Apple Development signing identity and DEVELOPMENT_TEAM." >&2; \
		echo "Example: make bundle-widget CODESIGN_IDENTITY=\"Apple Development: ...\" DEVELOPMENT_TEAM=XXXXXXXXXX" >&2; \
		exit 1; \
	fi; \
	rm -rf "$(XCODE_DERIVED)" "$(APP)"; \
	xcodebuild \
		-project "$(APP_NAME).xcodeproj" \
		-scheme "$(APP_NAME)" \
		-configuration "$(XCODE_CONFIG)" \
		-derivedDataPath "$(XCODE_DERIVED)" \
		CODE_SIGN_STYLE=Manual \
		CODE_SIGN_IDENTITY="$$IDENTITY" \
		DEVELOPMENT_TEAM="$$TEAM" \
		PROVISIONING_PROFILE_SPECIFIER="" \
		build; \
	mkdir -p .build; \
	cp -R "$(XCODE_DERIVED)/Build/Products/$(XCODE_CONFIG)/$(APP_NAME).app" "$(APP)"; \
	test -d "$(APP)/Contents/PlugIns/$(WIDGET_NAME).appex" || { \
		echo "Missing $(APP)/Contents/PlugIns/$(WIDGET_NAME).appex" >&2; exit 1; \
	}; \
	codesign --verify --deep --strict "$(APP)"; \
	echo "Bundled with WidgetKit extension at $(APP)"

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

lint-baseline:
	@set -eu; \
	command -v jq >/dev/null 2>&1 || { echo "Error: jq is required for make lint-baseline." >&2; exit 1; }; \
	raw="$$(mktemp .swiftlint-baseline.raw.XXXXXX)"; \
	tmp="$$(mktemp .swiftlint-baseline.json.XXXXXX)"; \
	trap 'rm -f "$$raw" "$$tmp"' EXIT; \
	status=0; \
	swiftlint lint --write-baseline "$$raw" || status=$$?; \
	if [ "$$status" -ne 0 ] && [ "$$status" -ne 2 ]; then exit "$$status"; fi; \
	test -s "$$raw" || { echo "Error: swiftlint did not write a baseline file (exit $$status)." >&2; exit 1; }; \
	jq -S 'sort_by(.violation.location.file, .violation.location.line, .violation.location.character, .violation.ruleIdentifier)' "$$raw" > "$$tmp"; \
	chmod 644 "$$tmp"; \
	mv "$$tmp" .swiftlint-baseline.json

lint-baseline-check:
	scripts/check-swiftlint-baseline-format.sh

lint-baseline-ratchet:
	@set -eu; \
	command -v python3 >/dev/null 2>&1 || { echo "Error: python3 is required for make lint-baseline-ratchet." >&2; exit 1; }; \
	ref="$(BASE_REF)"; \
	if [ -z "$$ref" ]; then \
		if git rev-parse --verify --quiet origin/main >/dev/null 2>&1; then \
			ref="origin/main"; \
		elif git rev-parse --verify --quiet main >/dev/null 2>&1; then \
			ref="main"; \
		else \
			echo "Error: could not resolve base ref (tried 'origin/main' and 'main')." >&2; \
			echo "Override with: make lint-baseline-ratchet BASE_REF=<git-ref>" >&2; \
			exit 1; \
		fi; \
	elif ! git rev-parse --verify --quiet "$$ref" >/dev/null 2>&1; then \
		echo "Error: git ref '$$ref' does not exist." >&2; \
		echo "Override with: make lint-baseline-ratchet BASE_REF=<git-ref>" >&2; \
		exit 1; \
	fi; \
	base="$$(mktemp)"; \
	trap 'rm -f "$$base"' EXIT; \
	if ! git show "$$ref:.swiftlint-baseline.json" > "$$base" 2>/dev/null; then \
		echo "Error: .swiftlint-baseline.json not found at git ref '$$ref'." >&2; \
		echo "Override with: make lint-baseline-ratchet BASE_REF=<git-ref>" >&2; \
		exit 1; \
	fi; \
	python3 scripts/check-swiftlint-baseline-ratchet.py "$$base" .swiftlint-baseline.json

install-hooks:
	pre-commit install
