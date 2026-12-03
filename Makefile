# Cosign: build, test, run, and install from the command line.
# The Xcode project is generated from project.yml (XcodeGen) and not committed.
#
# Debug builds are "Cosign Dev" (bundle id com.scottsmith.cosign.debug, data in
# ~/Library/Application Support/Cosign Dev). Release is the installed "Cosign"
# (/Applications/Cosign.app, com.scottsmith.cosign).

export PATH := /opt/homebrew/bin:/usr/local/bin:$(HOME)/.local/bin:$(PATH)

PROJECT := Cosign.xcodeproj
DERIVED := build.noindex
LSREGISTER := /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
VERSION ?= $(shell git describe --tags --abbrev=0 2>/dev/null | sed 's/^v//' || echo 1.0.0)
BUILD_NUMBER ?= $(shell git rev-list --count HEAD 2>/dev/null || echo 1)
XCODEBUILD := xcodebuild -project $(PROJECT) -scheme Cosign -configuration Debug -derivedDataPath $(DERIVED) LS_REGISTER_PRODUCT=NO
XCODEBUILD_RELEASE := xcodebuild -project $(PROJECT) -scheme Cosign -configuration Release -derivedDataPath $(DERIVED) MARKETING_VERSION="$(VERSION)" CURRENT_PROJECT_VERSION="$(BUILD_NUMBER)" LS_REGISTER_PRODUCT=NO
APP := $(DERIVED)/Build/Products/Debug/Cosign.app
RELEASE_APP := $(DERIVED)/Build/Products/Release/Cosign.app
INSTALLED := /Applications/Cosign.app

.PHONY: build test test-package test-app run release install icons project clean

build: project
	@mkdir -p $(DERIVED) && touch $(DERIVED)/.metadata_never_index
	$(XCODEBUILD) build

test: test-package test-app

test-package:
	cd Packages/CosignCore && swift test
	cd Packages/CosignVoice && swift test

test-app: project
	@mkdir -p $(DERIVED) && touch $(DERIVED)/.metadata_never_index
	$(XCODEBUILD) test
	@if [ -d '$(APP)' ]; then $(LSREGISTER) -u '$(APP)' 2>/dev/null || true; fi

run: build
	open '$(APP)'

release: project
	@mkdir -p $(DERIVED) && touch $(DERIVED)/.metadata_never_index
	$(XCODEBUILD_RELEASE) build

install: release
	@if pgrep -f '^$(INSTALLED)/Contents/MacOS/Cosign' >/dev/null; then \
		echo "Stopping running Cosign before installing update..."; \
		osascript -e 'tell application "Cosign" to quit' 2>/dev/null || pkill -f '^$(INSTALLED)/Contents/MacOS/Cosign' 2>/dev/null || true; \
		sleep 1; \
	fi
	rm -rf '$(INSTALLED).installing'
	ditto '$(RELEASE_APP)' '$(INSTALLED).installing'
	rm -rf '$(INSTALLED)'
	mv '$(INSTALLED).installing' '$(INSTALLED)'
	touch '$(INSTALLED)'
	@find '$(DERIVED)' build -name '*.app' -exec '$(LSREGISTER)' -u '{}' \; 2>/dev/null || true
	@rm -rf '$(RELEASE_APP)' '$(APP)'
	@'$(LSREGISTER)' -gc 2>/dev/null || true
	'$(LSREGISTER)' -f '$(INSTALLED)'
	@mdimport '$(INSTALLED)' 2>/dev/null || true
	@echo "Installed $(INSTALLED) ($(VERSION) build $(BUILD_NUMBER))"

icons:
	swift Tools/make-icon.swift App/Assets.xcassets

project: $(PROJECT)

$(PROJECT): project.yml App AppTests
	xcodegen generate
	@touch $(PROJECT)

clean:
	@find '$(DERIVED)' build -name '*.app' -exec '$(LSREGISTER)' -u '{}' \; 2>/dev/null || true
	rm -rf $(DERIVED) build $(PROJECT) Packages/CosignCore/.build Packages/CosignVoice/.build
