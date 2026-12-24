APP_NAME := ScrollAxis
VERSION ?= 1.0.0
BUILD_NUM ?= 102
ARCH := arm64
TARGET := $(ARCH)-apple-macos14.0

SDK_PATH := $(shell xcrun --sdk macosx --show-sdk-path)
SWIFTC := $(shell xcrun --find swiftc)
CLANG := $(shell xcrun --find clang)

BUILD_DIR := build
APP_BUNDLE := $(BUILD_DIR)/$(APP_NAME).app
APP_CONTENTS := $(APP_BUNDLE)/Contents
APP_MACOS := $(APP_CONTENTS)/MacOS
APP_RESOURCES := $(APP_CONTENTS)/Resources

# Build ScrollAxis.prefPane OUTSIDE ScrollAxis.app so LaunchServices NEVER indexes two org.scrollaxis.prefpane bundles!
PREFPANE_BUNDLE := $(BUILD_DIR)/$(APP_NAME).prefPane
PREFPANE_CONTENTS := $(PREFPANE_BUNDLE)/Contents
PREFPANE_MACOS := $(PREFPANE_CONTENTS)/MacOS
PREFPANE_RESOURCES := $(PREFPANE_CONTENTS)/Resources

SHARED_SOURCES := \
	Sources/Shared/SharedModels.swift \
	Sources/Shared/Localization.swift \
	Sources/Shared/SharedStore.swift \
	Sources/Shared/LaunchAgentManager.swift

ENGINE_SOURCES := \
	Sources/Engine/HIDSymbolBridge.swift \
	Sources/Engine/HIDDeviceResolver.swift \
	Sources/Engine/SmoothThumbWheelAnimator.swift \
	Sources/Engine/DriverConflictDetector.swift \
	Sources/Engine/IndicatorShield.swift \
	Sources/Engine/ZeroCapsuleTouchEngine.swift \
	Sources/Engine/OTAUpdater.swift \
	Sources/Engine/ScrollEngine.swift

UI_SOURCES := \
	Sources/UI/ScrollAxisSettingsView.swift

APP_SOURCES := \
	$(SHARED_SOURCES) \
	$(ENGINE_SOURCES) \
	$(UI_SOURCES) \
	Sources/App/ScrollAxisMain.swift

PREFPANE_OBJC_SOURCES := \
	Sources/PrefPane/ScrollAxisPrefPane.m

SWIFT_COMMON_FLAGS := \
	-target $(TARGET) \
	-sdk "$(SDK_PATH)" \
	-swift-version 5 \
	-O \
	-whole-module-optimization \
	-parse-as-library

OBJC_PREFPANE_FLAGS := \
	-bundle \
	-fobjc-arc \
	-O2 \
	-Wall \
	-Wno-unused-parameter \
	-target $(ARCH)-apple-macos11.0 \
	-isysroot "$(SDK_PATH)"

APP_FRAMEWORKS := \
	-framework Cocoa \
	-framework SwiftUI \
	-framework ApplicationServices \
	-framework IOKit \
	-framework CoreGraphics

PREFPANE_FRAMEWORKS := \
	-framework Cocoa \
	-framework PreferencePanes

LSREGISTER := /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

.PHONY: all build icon install verify dmg publish uninstall clean

all: build

icon: $(BUILD_DIR)/AppIcon.icns

$(BUILD_DIR)/AppIcon.icns: scripts/generate_icon.swift
	@mkdir -p "$(BUILD_DIR)"
	@echo "==> Generating native Retina vector icon (AppIcon.icns)..."
	@"$(SWIFTC)" -target $(TARGET) -sdk "$(SDK_PATH)" -framework Cocoa -framework CoreGraphics scripts/generate_icon.swift -o "$(BUILD_DIR)/gen_icon"
	@"$(BUILD_DIR)/gen_icon" "$(BUILD_DIR)/AppIcon.iconset"
	@/usr/bin/iconutil -c icns "$(BUILD_DIR)/AppIcon.iconset" -o "$(BUILD_DIR)/AppIcon.icns"
	@rm -rf "$(BUILD_DIR)/AppIcon.iconset" "$(BUILD_DIR)/gen_icon"

build: $(BUILD_DIR)/AppIcon.icns
	@echo "==> Building $(APP_NAME) v$(VERSION) (build $(BUILD_NUM), $(ARCH) native, Command Line Tools)..."
	@mkdir -p "$(APP_MACOS)" "$(APP_RESOURCES)" "$(PREFPANE_MACOS)" "$(PREFPANE_RESOURCES)"

	@echo "==> Compiling Pure Objective-C System Settings seat ($(APP_NAME).prefPane — standalone top-level bundle)..."
	@"$(CLANG)" $(OBJC_PREFPANE_FLAGS) \
		-ISources/PrefPane \
		$(PREFPANE_OBJC_SOURCES) \
		$(PREFPANE_FRAMEWORKS) \
		-o "$(PREFPANE_MACOS)/ScrollAxisPrefPane"

	@cp Resources/PrefPaneInfo.plist "$(PREFPANE_CONTENTS)/Info.plist"
	@/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $(VERSION)" "$(PREFPANE_CONTENTS)/Info.plist"
	@/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $(BUILD_NUM)" "$(PREFPANE_CONTENTS)/Info.plist"
	@cp "$(BUILD_DIR)/AppIcon.icns" "$(PREFPANE_RESOURCES)/AppIcon.icns"

	@chmod +x scripts/ensure_local_cert.sh
	@./scripts/ensure_local_cert.sh --resign-bundle "$(PREFPANE_BUNDLE)"
	@/usr/bin/ditto -c -k --sequesterRsrc --keepParent "$(PREFPANE_BUNDLE)" "$(APP_RESOURCES)/ScrollAxisPrefPane.zip"

	@echo "==> Compiling Dual-Engine Scroll Coordinator & 120Hz Control Center ($(APP_NAME).app)..."
	@"$(SWIFTC)" $(SWIFT_COMMON_FLAGS) \
		-module-name ScrollAxis \
		$(APP_SOURCES) \
		$(APP_FRAMEWORKS) \
		-o "$(APP_MACOS)/$(APP_NAME)"

	@cp Resources/AppInfo.plist "$(APP_CONTENTS)/Info.plist"
	@/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $(VERSION)" "$(APP_CONTENTS)/Info.plist"
	@/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $(BUILD_NUM)" "$(APP_CONTENTS)/Info.plist"
	@cp "$(BUILD_DIR)/AppIcon.icns" "$(APP_RESOURCES)/AppIcon.icns"
	@cp scripts/ensure_local_cert.sh "$(APP_RESOURCES)/ensure_local_cert.sh"
	@chmod +x "$(APP_RESOURCES)/ensure_local_cert.sh"

	@echo "==> Anchoring code signature via persistent local certificate..."
	@./scripts/ensure_local_cert.sh --resign-bundle "$(APP_BUNDLE)"
	@echo "==> Build complete: $(APP_BUNDLE) + $(PREFPANE_BUNDLE)"

install: build
	@echo "==> Stopping previous daemon & recycling System Settings preference pane host..."
	@/bin/launchctl bootout "gui/$$(id -u)/org.scrollaxis.daemon" 2>/dev/null || true
	@pkill -x "$(APP_NAME)" 2>/dev/null || true
	@pkill -f "legacyLoader" 2>/dev/null || true
	@pkill -f "cacheAssistant" 2>/dev/null || true
	@killall "System Settings" 2>/dev/null || true
	@rm -rf "$(HOME)/Library/Caches/com.apple.preferencepanes.usercache" "$(HOME)/Library/Caches/com.apple.preferencepanes.searchindexcache" 2>/dev/null || true
	@sleep 0.35
	@if [ -x "$(LSREGISTER)" ]; then \
		"$(LSREGISTER)" -u "/Applications/$(APP_NAME).app/Contents/Resources/$(APP_NAME).prefPane" >/dev/null 2>&1 || true; \
	fi
	@CFG_FILE="$(HOME)/Library/Application Support/$(APP_NAME)/config.json"; \
	if [ ! -f "$$CFG_FILE" ] || ! grep -q '"proEventTap"' "$$CFG_FILE" 2>/dev/null; then \
		echo "==> Zero-Hook Touch-Sense Mode active: revoking legacy org.scrollaxis.app keyboard/mouse permissions so macOS removes 'Accessing Keyboard and Mouse' immediately..."; \
		/usr/bin/tccutil reset Accessibility org.scrollaxis.app 2>/dev/null || true; \
		/usr/bin/tccutil reset PostEvent org.scrollaxis.app 2>/dev/null || true; \
		/usr/bin/tccutil reset ListenEvent org.scrollaxis.app 2>/dev/null || true; \
	elif [ -d "/Applications/$(APP_NAME).app" ]; then \
		OLD_REQ="$$(/usr/bin/codesign -d -r- "/Applications/$(APP_NAME).app" 2>/dev/null | grep 'designated =>' || true)"; \
		NEW_REQ="$$(/usr/bin/codesign -d -r- "$(APP_BUNDLE)" 2>/dev/null | grep 'designated =>' || true)"; \
		if [ "$$OLD_REQ" != "$$NEW_REQ" ] || /usr/bin/codesign -dvv "/Applications/$(APP_NAME).app" 2>&1 | grep -q "Signature=adhoc"; then \
			echo "==> Code-signing requirement changed since previous install; clearing stale TCC csreq rows once..."; \
			/usr/bin/tccutil reset Accessibility org.scrollaxis.app 2>/dev/null || true; \
			/usr/bin/tccutil reset PostEvent org.scrollaxis.app 2>/dev/null || true; \
			/usr/bin/tccutil reset ListenEvent org.scrollaxis.app 2>/dev/null || true; \
		else \
			echo "==> Persistent local certificate anchor matches existing install; preserving Pro Mode Override grant."; \
		fi; \
	fi
	@echo "==> Installing /Applications/$(APP_NAME).app & ~/Library/PreferencePanes/$(APP_NAME).prefPane (zero duplicate bundle ID)..."
	@rm -rf "/Applications/$(APP_NAME).app"
	@/usr/bin/ditto "$(APP_BUNDLE)" "/Applications/$(APP_NAME).app"
	@mkdir -p "$(HOME)/Library/PreferencePanes"
	@rm -rf "$(HOME)/Library/PreferencePanes/$(APP_NAME).prefPane"
	@/usr/bin/ditto "$(PREFPANE_BUNDLE)" "$(HOME)/Library/PreferencePanes/$(APP_NAME).prefPane"
	@/usr/bin/xattr -cr "/Applications/$(APP_NAME).app" "$(HOME)/Library/PreferencePanes/$(APP_NAME).prefPane" 2>/dev/null || true
	@if [ -x "$(LSREGISTER)" ]; then \
		"$(LSREGISTER)" -f "/Applications/$(APP_NAME).app" >/dev/null 2>&1 || true; \
		"$(LSREGISTER)" -f "$(HOME)/Library/PreferencePanes/$(APP_NAME).prefPane" >/dev/null 2>&1 || true; \
	fi
	@echo "==> Launching $(APP_NAME) v$(VERSION) (build $(BUILD_NUM)) in background via LaunchServices..."
	@/usr/bin/open -a "/Applications/$(APP_NAME).app"
	@echo "==> Installed cleanly!"

verify:
	@echo "==> Verifying staged or installed $(APP_NAME) artifacts..."
	@TARGET_APP="$(APP_BUNDLE)"; \
	if [ ! -d "$$TARGET_APP" ]; then TARGET_APP="/Applications/$(APP_NAME).app"; fi; \
	TARGET_PANE="$(PREFPANE_BUNDLE)"; \
	if [ ! -d "$$TARGET_PANE" ]; then TARGET_PANE="$(HOME)/Library/PreferencePanes/$(APP_NAME).prefPane"; fi; \
	test -d "$$TARGET_APP" || (echo "Error: ScrollAxis.app not found. Build or install first." && exit 1); \
	test -d "$$TARGET_PANE" || (echo "Error: ScrollAxis.prefPane not found. Build or install first." && exit 1); \
	if [ -d "$$TARGET_APP/Contents/Resources/$(APP_NAME).prefPane" ]; then \
		echo "FATAL: Duplicate nested .prefPane found inside ScrollAxis.app!"; exit 1; \
	fi; \
	PANE_BIN="$$TARGET_PANE/Contents/MacOS/ScrollAxisPrefPane"; \
	echo "  [1/4] Checking arm64 Mach-O architectures & zero nested duplicate .prefPane..."; \
	/usr/bin/file "$$TARGET_APP/Contents/MacOS/$(APP_NAME)" | grep -q "Mach-O 64-bit executable arm64"; \
	/usr/bin/file "$$PANE_BIN" | grep -q "Mach-O 64-bit bundle arm64"; \
	echo "  [2/4] Verifying Pure Objective-C ABI (zero SwiftUI / zero libswift inside ScrollAxis.prefPane)..."; \
	if /usr/bin/otool -L "$$PANE_BIN" | grep -E -q "SwiftUI|libswift"; then \
		echo "FATAL: Swift/SwiftUI linked into ScrollAxisPrefPane!"; exit 1; \
	fi; \
	echo "    Confirmed 100% Pure Objective-C / AppKit Mach-O bundle (zero Swift/SwiftUI dylibs, zero duplicate bundle ID)."; \
	echo "  [3/4] Verifying code signatures..."; \
	/usr/bin/codesign --verify --deep --strict "$$TARGET_APP"; \
	/usr/bin/codesign --verify --deep --strict "$$TARGET_PANE"; \
	/usr/bin/codesign -dvv "$$TARGET_APP" 2>&1 | grep -E "Authority=|Signature=" | head -n 2; \
	echo "  [4/4] Stress-testing 12 unselect/reselect cycles on ScrollAxis.prefPane..."; \
	mkdir -p "$(BUILD_DIR)"; \
	"$(CLANG)" -fobjc-arc -Wall -target $(TARGET) -isysroot "$(SDK_PATH)" -framework Cocoa -framework PreferencePanes scripts/verify_pane.m -o "$(BUILD_DIR)/verify_pane"; \
	"$(BUILD_DIR)/verify_pane" "$$TARGET_PANE"; \
	rm -f "$(BUILD_DIR)/verify_pane"
	@echo "==> All verification checks PASSED."

dmg:
	@chmod +x scripts/build-dmg.sh
	@VERSION="$(VERSION)" BUILD_NUM="$(BUILD_NUM)" ./scripts/build-dmg.sh

publish:
	@chmod +x scripts/publish_to_github.sh
	@VERSION="$(VERSION)" BUILD_NUM="$(BUILD_NUM)" ./scripts/publish_to_github.sh "$(VERSION)"

uninstall:
	@echo "==> Uninstalling $(APP_NAME) completely..."
	@/bin/launchctl bootout "gui/$$(id -u)/org.scrollaxis.daemon" 2>/dev/null || true
	@pkill -x "$(APP_NAME)" 2>/dev/null || true
	@pkill -f "legacyLoader" 2>/dev/null || true
	@pkill -f "cacheAssistant" 2>/dev/null || true
	@/usr/bin/tccutil reset Accessibility org.scrollaxis.app 2>/dev/null || true
	@/usr/bin/tccutil reset PostEvent org.scrollaxis.app 2>/dev/null || true
	@/usr/bin/tccutil reset ListenEvent org.scrollaxis.app 2>/dev/null || true
	@rm -f "$(HOME)/Library/LaunchAgents/org.scrollaxis.daemon.plist"
	@rm -rf "$(HOME)/Library/PreferencePanes/$(APP_NAME).prefPane"
	@rm -rf "$(HOME)/Library/Application Support/$(APP_NAME)"
	@rm -rf "/Applications/$(APP_NAME).app"
	@echo "==> $(APP_NAME) cleanly removed."

clean:
	@rm -rf "$(BUILD_DIR)" dist
