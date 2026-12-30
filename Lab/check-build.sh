#!/bin/bash
set -euo pipefail
products="${1:-.build/ios/Build/Products}"
phone="$products/Release-iphoneos/NearDesk.app"
mac="$products/Release/NearDeskHost.app"
test -f "$phone/NearDesk"
test -x "$mac/Contents/MacOS/NearDeskHost"
codesign --verify --strict "$mac"
test "$(plutil -extract CFBundleShortVersionString raw "$phone/Info.plist")" = 0.12.0
test "$(plutil -extract CFBundleShortVersionString raw "$mac/Contents/Info.plist")" = 0.12.0
test "$(plutil -extract CFBundleVersion raw "$phone/Info.plist")" = 12
test "$(plutil -extract CFBundleVersion raw "$mac/Contents/Info.plist")" = 12
test "$(plutil -extract LSUIElement raw "$mac/Contents/Info.plist")" = true
test "$(plutil -extract CFBundleIdentifier raw "$phone/Info.plist")" = local.neardesk.duo
test "$(plutil -extract CFBundleIdentifier raw "$mac/Contents/Info.plist")" = local.neardesk.host
test -n "$(plutil -extract NSMicrophoneUsageDescription raw "$phone/Info.plist")"
if plutil -extract NSMicrophoneUsageDescription raw "$mac/Contents/Info.plist" >/dev/null 2>&1; then exit 1; fi
echo 'PASS release candidate identities and phone-only microphone permission'
for app in "$phone" "$mac"; do
  plist="$app/Info.plist"
  if test -f "$app/Contents/Info.plist"; then plist="$app/Contents/Info.plist"; fi
  resources="$app"
  if test -d "$app/Contents/Resources"; then resources="$app/Contents/Resources"; fi
  test -s "$resources/Notices.txt"
  cmp "$(dirname "$0")/../PRIVACY.md" "$resources/PRIVACY.md"
  grep -Fq 'LicenseRef-MITNC-1.0' "$resources/Notices.txt"
  for dependency in swift-asn1 swift-certificates swift-crypto; do
    grep -q "^$dependency " "$resources/Notices.txt"
  done
  privacy="$resources/PrivacyInfo.xcprivacy"
  plutil -lint "$privacy" >/dev/null
  test "$(plutil -extract NSPrivacyTracking raw "$privacy")" = false
  test "$(plutil -extract NSPrivacyAccessedAPITypes.0.NSPrivacyAccessedAPITypeReasons.0 raw "$privacy")" = CA92.1
  test "$(plutil -extract NSPrivacyAccessedAPITypes.1.NSPrivacyAccessedAPITypeReasons.0 raw "$privacy")" = 35F9.1
  test "$(plutil -extract NSBonjourServices.0 raw "$plist")" = '_neardesk._udp'
  test "$(plutil -extract NSBonjourServices.1 raw "$plist")" = '_nd-request._udp'
  if find "$app" \( -iname '*.p12' -o -iname '*.key' -o -iname 'LabPhone' -o -iname '*Probe*' -o -iname '*.pem' \) -print | grep .; then
    echo 'Unexpected fixture in release build'
    exit 1
  fi
done
echo 'PASS original Bonjour services, bundled privacy policy, local notices and privacy manifests'
binary_strings="$(strings "$phone/NearDesk")"
if grep -E 'NEARDESK_PORT|laptop-preview|bonjour-ui|loopback-ui|NearDeskProbe|LabPhone|testInvitation|testPhone|testHost|lab-only|DemoSource|ScreenEncoder' <<< "$binary_strings"; then
  echo 'Simulator or Mac harness found in phone binary'
  exit 1
fi
echo 'PASS Release iPhone, no test fixture or debug connection flags'
echo 'PASS Release Mac application, verified local code signature, no bundled test identities'
