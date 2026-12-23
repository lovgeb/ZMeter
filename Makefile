APP_NAME := ZMeter
CLI_NAME := zmeter
WIDGET_NAME := ZMeterWidget
CONFIG ?= release
XCODE_CONFIG ?= Release
SIGNING_MODE ?= auto
CODESIGN_IDENTITY ?=
DEVELOPMENT_TEAM ?=
BUNDLE_ENTITLEMENTS := Resources/ZMeter-Bundle.entitlements
WIDGET_ADHOC_ENTITLEMENTS := Resources/ZMeterWidget-AdHoc.entitlements
CODESIGN_ADHOC_FLAGS := --force --options runtime
APP := .build/$(APP_NAME).app
XCODE_DERIVED := .build/xcode
ZIP := .build/$(APP_NAME).app.zip
CHECKSUMS := .build/SHA256SUMS.txt
CLI_INSTALL_DIR ?= /usr/local/bin
BASE_REF ?=

.PHONY: all build test check-version bundle install-cli xcodeproj bundle-widget dist checksum run clean lint lint-baseline lint-baseline-check lint-baseline-ratchet format format-check install-hooks

all: bundle

build:
	swift build -c $(CONFIG)

test:
	swift test

check-version:
	python3 scripts/check-version.py

xcodeproj:
	@command -v xcodegen >/dev/null 2>&1 || { \
		echo "Error: xcodegen is required to generate $(APP_NAME).xcodeproj. Install via: brew install xcodegen" >&2; \
		exit 1; \
	}
	xcodegen generate --spec project.yml

bundle: xcodeproj
	@set -eu; \
	MODE="$(SIGNING_MODE)"; \
	IDENTITY="$(CODESIGN_IDENTITY)"; \
	TEAM="$(DEVELOPMENT_TEAM)"; \
	case "$$MODE" in \
		auto|signed|adhoc) ;; \
		*) echo "Error: Invalid SIGNING_MODE '$$MODE' (expected auto, signed, or adhoc)." >&2; exit 1 ;; \
	esac; \
	if [ "$$IDENTITY" = "-" ]; then \
		if [ "$$MODE" = "signed" ]; then \
			echo "Error: SIGNING_MODE=signed cannot be combined with CODESIGN_IDENTITY=-." >&2; \
			exit 1; \
		fi; \
		MODE="adhoc"; \
	fi; \
	if [ "$$MODE" != "adhoc" ]; then \
		if [ -z "$$IDENTITY" ]; then \
			IDENTITY=$$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Developer ID Application:/ {print $$2; exit}'); \
		fi; \
		if [ -z "$$IDENTITY" ]; then \
			IDENTITY=$$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development:/ {print $$2; exit}'); \
		fi; \
		if [ -z "$$TEAM" ] && [ -n "$$IDENTITY" ]; then \
			TEAM=$$(security find-certificate -c "$$IDENTITY" -p 2>/dev/null | openssl x509 -noout -subject 2>/dev/null | sed -nE 's/.*OU=([A-Z0-9]+).*/\1/p'); \
		fi; \
		if [ -n "$$IDENTITY" ] && [ -n "$$TEAM" ]; then \
			MODE="signed"; \
		elif [ "$$MODE" = "signed" ] || [ -n "$(CODESIGN_IDENTITY)" ]; then \
			echo "Error: Signed WidgetKit builds require both an Apple signing identity (CODESIGN_IDENTITY) and DEVELOPMENT_TEAM." >&2; \
			echo "Example: make bundle SIGNING_MODE=signed CODESIGN_IDENTITY=\"Developer ID Application: ...\" DEVELOPMENT_TEAM=XXXXXXXXXX" >&2; \
			echo "Or run an explicit ad-hoc unsigned build: make bundle SIGNING_MODE=adhoc" >&2; \
			exit 1; \
		else \
			echo "Warning: No Apple signing identity / DEVELOPMENT_TEAM found; falling back to explicit ad-hoc unsigned build." >&2; \
			echo "Warning: App Group entitlements will be stripped (WidgetKit App Group sharing requires Apple code signing)." >&2; \
			MODE="adhoc"; \
		fi; \
	else \
		echo "Info: Explicit ad-hoc unsigned build (SIGNING_MODE=adhoc). App Group entitlements will be stripped because WidgetKit App Group sharing requires Apple code signing."; \
	fi; \
	rm -rf "$(XCODE_DERIVED)" "$(APP)"; \
	if [ "$$MODE" = "signed" ]; then \
		case "$$IDENTITY" in \
			*"Developer ID"*) \
				xcodebuild \
					-project "$(APP_NAME).xcodeproj" \
					-scheme "$(APP_NAME)" \
					-configuration "$(XCODE_CONFIG)" \
					-derivedDataPath "$(XCODE_DERIVED)" \
					CODE_SIGN_STYLE=Manual \
					CODE_SIGN_IDENTITY="$$IDENTITY" \
					DEVELOPMENT_TEAM="$$TEAM" \
					PROVISIONING_PROFILE_SPECIFIER="" \
					OTHER_CODE_SIGN_FLAGS="--timestamp" \
					build ;; \
			*) \
				xcodebuild \
					-project "$(APP_NAME).xcodeproj" \
					-scheme "$(APP_NAME)" \
					-configuration "$(XCODE_CONFIG)" \
					-derivedDataPath "$(XCODE_DERIVED)" \
					CODE_SIGN_STYLE=Manual \
					CODE_SIGN_IDENTITY="$$IDENTITY" \
					DEVELOPMENT_TEAM="$$TEAM" \
					PROVISIONING_PROFILE_SPECIFIER="" \
					build ;; \
		esac; \
		mkdir -p .build; \
		cp -R "$(XCODE_DERIVED)/Build/Products/$(XCODE_CONFIG)/$(APP_NAME).app" "$(APP)"; \
		codesign -d --entitlements :- "$(APP)" 2>/dev/null | grep -Fq "$$TEAM.com.zmeter.menubar" || { \
			echo "Error: App Group entitlement ($$TEAM.com.zmeter.menubar) missing on $(APP)" >&2; exit 1; \
		}; \
	else \
		xcodebuild \
			-project "$(APP_NAME).xcodeproj" \
			-scheme "$(APP_NAME)" \
			-configuration "$(XCODE_CONFIG)" \
			-derivedDataPath "$(XCODE_DERIVED)" \
			CODE_SIGNING_ALLOWED=NO \
			CODE_SIGNING_REQUIRED=NO \
			CODE_SIGN_IDENTITY="" \
			DEVELOPMENT_TEAM="" \
			build; \
		mkdir -p .build; \
		cp -R "$(XCODE_DERIVED)/Build/Products/$(XCODE_CONFIG)/$(APP_NAME).app" "$(APP)"; \
		codesign $(CODESIGN_ADHOC_FLAGS) --sign "-" "$(APP)/Contents/Helpers/$(CLI_NAME)"; \
		codesign $(CODESIGN_ADHOC_FLAGS) --entitlements "$(WIDGET_ADHOC_ENTITLEMENTS)" --sign "-" "$(APP)/Contents/PlugIns/$(WIDGET_NAME).appex"; \
		codesign $(CODESIGN_ADHOC_FLAGS) --entitlements "$(BUNDLE_ENTITLEMENTS)" --sign "-" "$(APP)"; \
	fi; \
	test -x "$(APP)/Contents/MacOS/$(APP_NAME)" || { echo "Missing executable $(APP)/Contents/MacOS/$(APP_NAME)" >&2; exit 1; }; \
	test -x "$(APP)/Contents/Helpers/$(CLI_NAME)" || { echo "Missing bundled CLI $(APP)/Contents/Helpers/$(CLI_NAME)" >&2; exit 1; }; \
	test -d "$(APP)/Contents/PlugIns/$(WIDGET_NAME).appex" || { echo "Missing WidgetKit extension $(APP)/Contents/PlugIns/$(WIDGET_NAME).appex" >&2; exit 1; }; \
	codesign --verify --deep --strict "$(APP)"; \
	for target in "$(APP)" "$(APP)/Contents/Helpers/$(CLI_NAME)" "$(APP)/Contents/PlugIns/$(WIDGET_NAME).appex"; do \
		codesign -dv --verbose=4 "$$target" 2>&1 | grep -iq "flags=.*runtime" || { \
			echo "Error: Hardened Runtime flag missing on $$target" >&2; exit 1; \
		}; \
	done; \
	echo "Bundled at $(APP) (mode=$$MODE, includes $(CLI_NAME) CLI and $(WIDGET_NAME).appex)"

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

bundle-widget:
	$(MAKE) bundle SIGNING_MODE=signed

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
