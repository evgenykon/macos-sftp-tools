APP_NAME = SFTP Tools
BIN = SftpTools
BUNDLE = dist/$(APP_NAME).app
CONFIG ?= release

.PHONY: build app run snapshot selftest icon clean

build:
	swift build -c $(CONFIG)

app: build
	@mkdir -p "$(BUNDLE)/Contents/MacOS" "$(BUNDLE)/Contents/Resources"
	@cp ".build/$(CONFIG)/$(BIN)" "$(BUNDLE)/Contents/MacOS/$(BIN)"
	@printf '%s\n' \
	'<?xml version="1.0" encoding="UTF-8"?>' \
	'<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">' \
	'<plist version="1.0">' \
	'<dict>' \
	'  <key>CFBundleName</key><string>$(APP_NAME)</string>' \
	'  <key>CFBundleDisplayName</key><string>$(APP_NAME)</string>' \
	'  <key>CFBundleIdentifier</key><string>com.evgenykon.sftptools</string>' \
	'  <key>CFBundleExecutable</key><string>$(BIN)</string>' \
	'  <key>CFBundlePackageType</key><string>APPL</string>' \
	'  <key>CFBundleShortVersionString</key><string>1.0</string>' \
	'  <key>CFBundleVersion</key><string>1</string>' \
	'  <key>LSMinimumSystemVersion</key><string>14.0</string>' \
	'  <key>NSHighResolutionCapable</key><true/>' \
	'  <key>NSPrincipalClass</key><string>NSApplication</string>' \
	'  <key>CFBundleIconFile</key><string>AppIcon</string>' \
	'</dict>' \
	'</plist>' > "$(BUNDLE)/Contents/Info.plist"
	@if [ -f .build/AppIcon.icns ]; then cp .build/AppIcon.icns "$(BUNDLE)/Contents/Resources/AppIcon.icns"; fi
	@plutil -lint "$(BUNDLE)/Contents/Info.plist"
	@echo "Built $(BUNDLE)"

run: app
	open "$(BUNDLE)"

snapshot:
	swift build -c $(CONFIG)
	.build/$(CONFIG)/$(BIN) --snapshot .build/snapshot-client-idle.png client-idle
	.build/$(CONFIG)/$(BIN) --snapshot .build/snapshot-client-connected.png client-connected
	.build/$(CONFIG)/$(BIN) --snapshot .build/snapshot-server.png server
	.build/$(CONFIG)/$(BIN) --snapshot .build/snapshot-server-own.png server-own
	@echo "Snapshots in .build/"

selftest:
	swift build -c $(CONFIG)
	.build/$(CONFIG)/$(BIN) --selftest

icon:
	swift Tools/generate_icon.swift .build/AppIcon-1024.png
	@rm -rf .build/AppIcon.iconset && mkdir -p .build/AppIcon.iconset
	@sips -z 16 16 .build/AppIcon-1024.png --out .build/AppIcon.iconset/icon_16x16.png >/dev/null
	@sips -z 32 32 .build/AppIcon-1024.png --out .build/AppIcon.iconset/icon_16x16@2x.png >/dev/null
	@sips -z 32 32 .build/AppIcon-1024.png --out .build/AppIcon.iconset/icon_32x32.png >/dev/null
	@sips -z 64 64 .build/AppIcon-1024.png --out .build/AppIcon.iconset/icon_32x32@2x.png >/dev/null
	@sips -z 128 128 .build/AppIcon-1024.png --out .build/AppIcon.iconset/icon_128x128.png >/dev/null
	@sips -z 256 256 .build/AppIcon-1024.png --out .build/AppIcon.iconset/icon_128x128@2x.png >/dev/null
	@sips -z 256 256 .build/AppIcon-1024.png --out .build/AppIcon.iconset/icon_256x256.png >/dev/null
	@sips -z 512 512 .build/AppIcon-1024.png --out .build/AppIcon.iconset/icon_256x256@2x.png >/dev/null
	@sips -z 512 512 .build/AppIcon-1024.png --out .build/AppIcon.iconset/icon_512x512.png >/dev/null
	@cp .build/AppIcon-1024.png .build/AppIcon.iconset/icon_512x512@2x.png
	@iconutil -c icns .build/AppIcon.iconset -o .build/AppIcon.icns
	@echo "Icon: .build/AppIcon.icns"

clean:
	rm -rf .build dist
