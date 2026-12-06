# ── 版本（单一来源：Info.plist）──────────────────────────────────────
VERSION := $(shell /usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" \
	BilingualCaption/Resources/Info.plist 2>/dev/null || echo "unknown")

APP_NAME    = Parlavox
BINARY      = BilingualCaption
BUILD_DIR   = build
APP_BUNDLE  = $(BUILD_DIR)/app/$(APP_NAME).app
CONTENTS    = $(APP_BUNDLE)/Contents
DMG_DIR     = dist

.PHONY: build app dmg test clean help

## 编译：仅产出裸二进制到 .build/release/
## ⚠️  不更新 .app bundle，禁止用于运行验证；验证必须用 make app
build:
	swift build -c release 2>&1 | grep -E '(error:|warning:|Build complete|remark:)'

## ✅ 唯一可信的验证构建目标：编译 + 组装 .app bundle + ad-hoc 签名
## 通报"App 已重启"前必须附门禁：strings build/app/Parlavox.app/Contents/MacOS/BilingualCaption | grep "BilingualCaption/meetings"
## 注：sv_debug.txt(12字) 因 Swift SSO 不进 strings 段；用 ≥15字 的长字面量替代（BilingualCaption/meetings=25字）
app: build
	@echo "→ 组装 .app bundle  v$(VERSION)…"
	@rm -rf "$(APP_BUNDLE)"
	@mkdir -p "$(CONTENTS)/MacOS" "$(CONTENTS)/Resources"
	@# 二进制
	@cp ".build/release/$(BINARY)" "$(CONTENTS)/MacOS/"
	@# Info.plist（TCC 授权的核心，必须在 Contents/ 层）
	@cp "BilingualCaption/Resources/Info.plist" "$(CONTENTS)/"
	@# 应用图标
	@if [ -f "BilingualCaption/Resources/AppIcon.icns" ]; then \
		cp "BilingualCaption/Resources/AppIcon.icns" "$(CONTENTS)/Resources/AppIcon.icns"; \
	fi
	@# SPM 自动生成的资源包（如 WhisperKit 有附带资源）
	@find .build/release -maxdepth 1 -name "*.resources" \
		-exec cp -r {} "$(CONTENTS)/Resources/" \; 2>/dev/null || true
	@# 内置 Whisper 模型（如存在则打包，tiny 随包 = 断网可用）
	@if [ -d "BilingualCaption/Resources/WhisperModels" ]; then \
		echo "→ 打包内置 WhisperModels..."; \
		mkdir -p "$(CONTENTS)/Resources/WhisperModels"; \
		cp -R "BilingualCaption/Resources/WhisperModels/." "$(CONTENTS)/Resources/WhisperModels/"; \
		echo "  ✅ WhisperModels 已打包"; \
	fi
	@echo "→ Ad-hoc 签名（含 entitlements）…"
	@codesign --sign - --force \
		--entitlements BilingualCaption.entitlements \
		"$(APP_BUNDLE)"
	@echo "✅ $(APP_BUNDLE)"

## DMG：打包后封装为 DMG
dmg: app
	@mkdir -p "$(DMG_DIR)"
	@hdiutil create \
		-volname "$(APP_NAME)" \
		-srcfolder "$(APP_BUNDLE)" \
		-ov -format UDZO \
		"$(DMG_DIR)/$(APP_NAME)-v$(VERSION).dmg" 2>&1 | tail -3
	@echo "✅ $(DMG_DIR)/$(APP_NAME)-v$(VERSION).dmg"

## 运行（直接开启打好的 .app，无需装到 /Applications）
run: app
	@open "$(APP_BUNDLE)"

## 单元测试
test:
	swift test 2>&1 | grep -E '(error:|Test Suite|passed|failed|Executed)'

## 清理所有构建产物（保留源码）
clean:
	rm -rf "$(BUILD_DIR)" "$(DMG_DIR)" .build
	@echo "cleaned"

help:
	@echo ""
	@echo "  make build   只编译二进制（快，用于验证编译）"
	@echo "  make app     编译 + 组装 .app + 签名（首次跑用这个）"
	@echo "  make run     编译 + 组装 + 直接启动"
	@echo "  make dmg     编译 + .app + 打包 DMG 分发包"
	@echo "  make test    运行 swift test"
	@echo "  make clean   删除 build/ dist/ .build/"
	@echo ""
	@echo "  当前版本: v$(VERSION)"
	@echo ""
