APP_NAME = 会议同译助手
BUNDLE_ID = com.bilingual.caption
BUILD_DIR = build
DMG_DIR = dist
SCHEME = BilingualCaption
PROJECT = BilingualCaption.xcodeproj

.PHONY: build dmg clean test open

open:
	open $(PROJECT)

build:
	xcodebuild -project $(PROJECT) \
		-scheme $(SCHEME) \
		-configuration Release \
		-derivedDataPath $(BUILD_DIR) \
		CODE_SIGN_IDENTITY="-" \
		CODE_SIGNING_ALLOWED=YES \
		CODE_SIGNING_REQUIRED=NO \
		build 2>&1 | tail -20

dmg: build
	@mkdir -p $(DMG_DIR)
	@APP_PATH="$(BUILD_DIR)/Build/Products/Release/$(APP_NAME).app"; \
	if [ ! -d "$$APP_PATH" ]; then \
		echo "ERROR: App not found at $$APP_PATH"; exit 1; \
	fi; \
	hdiutil create -volname "$(APP_NAME)" \
		-srcfolder "$$APP_PATH" \
		-ov -format UDZO \
		"$(DMG_DIR)/$(APP_NAME)-v0.1.0.dmg" && \
	echo "✅ DMG created: $(DMG_DIR)/$(APP_NAME)-v0.1.0.dmg"

test:
	xcodebuild -project $(PROJECT) \
		-scheme BilingualCaptionTests \
		-configuration Debug \
		-derivedDataPath $(BUILD_DIR) \
		test 2>&1 | tail -20

clean:
	rm -rf $(BUILD_DIR) $(DMG_DIR)
	@echo "Cleaned build artifacts"
