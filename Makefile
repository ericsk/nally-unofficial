# Modernized Makefile for Nally (macOS Telnet/SSH BBS Client)

XCODEBUILD   ?= xcodebuild
SCHEME       ?= Nally
TEST_SCHEME  ?= TextSuiteTests
CONFIG       ?= Release
TEST_CONFIG  ?= Debug
SYMROOT      ?= $(CURDIR)/build
DERIVED_DATA ?= $(CURDIR)/build/DerivedData

.PHONY: all clean test install release help

all:
	$(XCODEBUILD) -scheme $(SCHEME) -configuration $(CONFIG) SYMROOT="$(SYMROOT)" -derivedDataPath "$(DERIVED_DATA)" build

clean:
	@echo "Cleaning Nally build artifacts..."
	@rm -rf "$(SYMROOT)"
	@rm -f Nally.xcodeproj/project.xcworkspace/xcuserdata/* 2>/dev/null || true
	@rm -f Nally.xcodeproj/xcuserdata/* 2>/dev/null || true
	@rm -f Nally.xcodeproj/*.mode1v3 Nally.xcodeproj/*.pbxuser 2>/dev/null || true
	@echo "Clean completed."

test:
	@echo "Running Nally unit test suites ($(TEST_CONFIG))..."
	$(XCODEBUILD) test -scheme $(TEST_SCHEME) -configuration $(TEST_CONFIG) SYMROOT="$(SYMROOT)" -derivedDataPath "$(DERIVED_DATA)"

install: all
	@echo "Installing Nally.app to /Applications..."
	@rm -rf /Applications/Nally.app
	@cp -R "$(SYMROOT)/$(CONFIG)/Nally.app" /Applications/
	@echo "Nally.app installed successfully."

release: all
	@echo "Packaging Nally release..."
	python3 Scripts/package.py "$(SYMROOT)/$(CONFIG)/Nally.app" --output-dir "$(SYMROOT)/dist"

help:
	@echo "Available make targets for Nally:"
	@echo "  all      - Build Nally.app in Release configuration (default target)"
	@echo "  clean    - Remove build artifacts and derived data cache"
	@echo "  test     - Execute Swift Testing unit test suites (Debug configuration)"
	@echo "  install  - Build and install Nally.app to /Applications"
	@echo "  release  - Build, verify code signature, and package Nally.app for distribution"
