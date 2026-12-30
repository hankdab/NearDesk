.DEFAULT_GOAL := test
.PHONY: test test-duo simulator device
test: test-duo
	swiftc Mac/Source.swift Mac/main.swift -o .build/loop
	.build/loop

test-duo:
	mkdir -p .build
	swiftc Shared/Desktop.swift Shared/Duo.swift Tests/main.swift -o .build/check
	.build/check

.PHONY: test-voice
test-voice:
	mkdir -p .build
	swiftc -parse-as-library -swift-version 5 -D NEARDESK_OFFLINE_VOICE \
		-target $$(uname -m)-apple-macosx15.2 -module-name VoiceOffline \
		$(addprefix Kit/Sources/NearDeskKit/,DeskError.swift Session.swift KeyboardInput.swift Voice.swift Packet.swift) \
		Phone/MicrophoneFramer.swift Host/Services/VoiceProcessing.swift Lab/VoiceOffline.swift -o .build/voice-offline
	.build/voice-offline

BUILD = xcodebuild -quiet -project NearDesk.xcodeproj -scheme NearDesk -derivedDataPath .build/ios
simulator:
	@test -n "$(SIM)" || (echo "Set SIM to an iPhone simulator UDID"; exit 1)
	xcrun simctl bootstatus "$(SIM)" -b
	$(BUILD) -destination "platform=iOS Simulator,id=$(SIM)" build
	xcrun simctl install "$(SIM)" .build/ios/Build/Products/Debug-iphonesimulator/NearDesk.app
	xcrun simctl launch --terminate-running-process "$(SIM)" local.neardesk.synthetic

device:
	$(BUILD) -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build

.PHONY: lab relay fixtures
fixtures:
	sh Lab/fixtures.sh

relay:
	mkdir -p .build
	swiftc -D LAB Shared/*.swift Mac/Source.swift Lab/main.swift -o .build/relay

lab: relay fixtures
	sh Lab/test.sh

.PHONY: viewer host connect
DIR = .build/$(shell cat .build/current-lab)
APP = $(DIR)/NearDesk.app
viewer:
	@test -n "$(SIM)" && test -f "$(DIR)/phone/local.p12"
	xcrun simctl bootstatus "$(SIM)" -b
	$(BUILD) -destination "platform=iOS Simulator,id=$(SIM)" build
	ditto .build/ios/Build/Products/Debug-iphonesimulator/NearDesk.app "$(APP)"
	ditto "$(DIR)/phone" "$(APP)/LabPhone"
	codesign --force --sign - "$(APP)"
	xcrun simctl install "$(SIM)" "$(APP)"
	openssl x509 -in "$(DIR)/phone.crt" -noout -fingerprint -sha256

host:
	.build/relay "$(DIR)" host

connect:
	@test -n "$(SIM)" && test -n "$(PORT)"
	SIMCTL_CHILD_NEARDESK_PORT=$(PORT) xcrun simctl launch --terminate-running-process "$(SIM)" local.neardesk.synthetic

# A dedicated Duo simulator keeps other test projects untouched.
.PHONY: duo-id duo duo-viewer duo-connect
duo-id:
	@mkdir -p .build
	@xcrun simctl list devices available | sed -nE 's/^ *NearDesk Duo QA \(([0-9A-F-]+)\).*/\1/p' | head -1 > .build/duo-id
	@if ! test -s .build/duo-id; then xcrun simctl create 'NearDesk Duo QA' com.apple.CoreSimulator.SimDeviceType.iPhone-Duo > .build/duo-id; fi

duo: duo-id
	$(MAKE) simulator SIM="$$(cat .build/duo-id)"

duo-viewer: duo-id
	$(MAKE) viewer SIM="$$(cat .build/duo-id)"

duo-connect: duo-id
	$(MAKE) connect SIM="$$(cat .build/duo-id)" PORT="$(PORT)"

.PHONY: mac run test-kit
mac:
	xcodebuild -quiet -project NearDesk.xcodeproj -scheme NearDeskHost -destination 'platform=macOS,arch=arm64' -derivedDataPath .build/ios -jobs 5 CODE_SIGN_IDENTITY=- build

run:
	./script/build_and_run.sh

test-kit:
	swift test -j 4 --package-path Kit

.PHONY: test-keyboard
test-keyboard: duo-id
	$(BUILD) -destination "platform=iOS Simulator,id=$$(cat .build/duo-id)" -parallel-testing-enabled NO -only-testing:NearDeskKeyboardTests test

.PHONY: test-ui
test-ui: duo-id
	$(BUILD) -destination "platform=iOS Simulator,id=$$(cat .build/duo-id)" -parallel-testing-enabled NO -only-testing:NearDeskUITests/PairingFlow test

.PHONY: test-mac
test-mac:
	xcodebuild -quiet -project NearDesk.xcodeproj -scheme NearDeskHost -destination 'platform=macOS,arch=arm64' -derivedDataPath .build/ios CODE_SIGN_IDENTITY=- -parallel-testing-enabled NO -only-testing:NearDeskHostTests test

.PHONY: test-duration
# Opt-in real-time soak. Isolated loopback and static synthetic desktop only.
test-duration:
	xcodebuild -quiet -project NearDesk.xcodeproj -scheme NearDeskHost -destination 'platform=macOS,arch=arm64' \
		-derivedDataPath .build/ios -jobs 4 CODE_SIGN_IDENTITY=- -parallel-testing-enabled NO \
		SWIFT_ACTIVE_COMPILATION_CONDITIONS='$(inherited) DEBUG NEARDESK_DURATION_TEST' \
		-test-timeouts-enabled YES -default-test-execution-time-allowance 2040 -maximum-test-execution-time-allowance 2100 \
		-only-testing:NearDeskHostTests/DirectSessionTests/testAcrossOldThirtyMinuteBoundary test

.PHONY: test-stream
test-stream: duo-id
	bash Lab/stream.sh

.PHONY: release-check
release-check:
	$(BUILD) -configuration Release -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO -jobs 5 build
	xcodebuild -quiet -project NearDesk.xcodeproj -scheme NearDeskHost -configuration Release -destination 'platform=macOS,arch=arm64' -derivedDataPath .build/ios -jobs 5 CODE_SIGN_IDENTITY=- build
	bash Lab/check-build.sh

.PHONY: host-signed local-app
# Preserve the Apple Developer identity when updating this Mac. A build alone
# does not touch the running application, System Settings or device records.
HOST_TEAM = $(if $(TEAM),$(TEAM),$(shell codesign -dv NearDeskHost.app 2>&1 | sed -n 's/^TeamIdentifier=//p'))
HOST_PRODUCT = .build/duo-host/Build/Products/Release/NearDeskHost.app
# The default signed build never promotes pre-0.8 pairing records.
# A personal upgrade can migrate a single unambiguous legacy Duo at the owner's request.
HOST_UPGRADE_FLAG = $(if $(filter 1,$(ADOPT_EXISTING_DUO)),SWIFT_ACTIVE_COMPILATION_CONDITIONS=NEARDESK_PERSONAL_UPGRADE,)
host-signed:
	@printf '%s\n' "$(HOST_TEAM)" | grep -Eq '^[A-Z0-9]{10}$$' || (echo 'Pass your existing Apple development team with TEAM=...'; exit 1)
	@umask 077; xcodebuild -quiet -project NearDesk.xcodeproj -scheme NearDeskHost -configuration Release \
		-destination 'platform=macOS,arch=arm64' -derivedDataPath .build/duo-host -jobs 5 \
		CODE_SIGN_STYLE=Automatic CODE_SIGN_IDENTITY="Apple Development" DEVELOPMENT_TEAM="$(HOST_TEAM)" \
		CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO $(HOST_UPGRADE_FLAG) build
	@codesign --verify --deep --strict "$(HOST_PRODUCT)"
	@codesign -dv "$(HOST_PRODUCT)" 2>&1 | grep -q "^TeamIdentifier=$(HOST_TEAM)$$"
	@test -s "$(HOST_PRODUCT)/Contents/Resources/AppIcon.icns"
	@echo 'PASS developer-signed NearDeskHost.app and AppIcon.icns'

local-app: host-signed
	@bash script/update_host.sh "$(HOST_PRODUCT)"

.PHONY: device-signed session-report
device-signed:
	@test -n "$(TEAM)" || (echo "Pass your Apple development team with TEAM=..."; exit 1)
	@mkdir -p .build/duo-device
	@umask 077; xcodebuild -quiet -project NearDesk.xcodeproj -scheme NearDesk -configuration Release \
		-destination 'generic/platform=iOS' -derivedDataPath .build/duo-device -jobs 5 \
		CODE_SIGN_STYLE=Automatic CODE_SIGN_IDENTITY="Apple Development" DEVELOPMENT_TEAM="$(TEAM)" clean build
	@codesign --verify --deep --strict .build/duo-device/Build/Products/Release-iphoneos/NearDesk.app
	@test "$$(plutil -extract CFBundleIdentifier raw .build/duo-device/Build/Products/Release-iphoneos/NearDesk.app/Info.plist)" = local.neardesk.duo
	@echo 'PASS verified developer-signed NearDesk.app in .build/duo-device/Build/Products/Release-iphoneos'

session-report:
	@python3 script/session_report.py
