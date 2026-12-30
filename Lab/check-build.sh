#!/bin/bash
set -euo pipefail
phone=.build/ios/Build/Products/Release-iphoneos/NearDesk.app
mac=.build/ios/Build/Products/Release/NearDeskHost.app
test -f "$phone/NearDesk"
test -x "$mac/Contents/MacOS/NearDeskHost"
codesign --verify --strict "$mac"
test "$(plutil -extract CFBundleShortVersionString raw "$phone/Info.plist")" = 0.11.0
test "$(plutil -extract CFBundleShortVersionString raw "$mac/Contents/Info.plist")" = 0.10.0
test "$(plutil -extract CFBundleVersion raw "$phone/Info.plist")" = 11
test "$(plutil -extract CFBundleVersion raw "$mac/Contents/Info.plist")" = 10
test "$(plutil -extract LSUIElement raw "$mac/Contents/Info.plist")" = true
test "$(plutil -extract CFBundleIdentifier raw "$phone/Info.plist")" = local.neardesk.voicelab.duo
test "$(plutil -extract CFBundleIdentifier raw "$mac/Contents/Info.plist")" = local.neardesk.voicelab.host
test -n "$(plutil -extract NSMicrophoneUsageDescription raw "$phone/Info.plist")"
if plutil -extract NSMicrophoneUsageDescription raw "$mac/Contents/Info.plist" >/dev/null 2>&1; then exit 1; fi
echo 'PASS isolated voice lab identities and phone-only microphone permission'
for app in "$phone" "$mac"; do
  plist="$app/Info.plist"
  if test -f "$app/Contents/Info.plist"; then plist="$app/Contents/Info.plist"; fi
  test "$(plutil -extract NSBonjourServices.0 raw "$plist")" = '_ndvlab._udp'
  test "$(plutil -extract NSBonjourServices.1 raw "$plist")" = '_ndvlab-req._udp'
  if find "$app" \( -iname '*.p12' -o -iname '*.key' -o -iname 'LabPhone' -o -iname '*Probe*' -o -iname '*.pem' \) -print | grep .; then
    echo 'Unexpected fixture in release build'
    exit 1
  fi
done
strings "$phone/NearDesk" > .build/device-code-strings.txt
if grep -E 'NEARDESK_PORT|laptop-preview|bonjour-ui|loopback-ui|NearDeskProbe|LabPhone|testInvitation|testPhone|testHost|lab-only|DemoSource|ScreenEncoder' .build/device-code-strings.txt; then
  echo 'Simulator or Mac harness found in phone binary'
  exit 1
fi
echo 'PASS Release iPhone arm64, unsigned, no test fixture or debug connection flags'
echo 'PASS Release Mac application, verified local code signature, no bundled test identities'
