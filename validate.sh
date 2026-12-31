#!/bin/bash
# 单独验收无凭据产物。不接受测试包或与候选正式版本不匹配的应用。
set -euo pipefail
for file in VoiceInk.zip Licenses.zip VoiceInk-Source.zip; do unzip -tq "out/$file"; done
unzip -p out/Licenses.zip Licenses/LICENSE | cmp - LICENSE
unzip -p out/VoiceInk-Source.zip VoiceInk-Source/VoiceInk/release/ForkPublicKey.txt | cmp - expected-key
ditto -xk out/VoiceInk.zip unpack
app="$PWD/unpack/VoiceInk.app"
test ! -e "$app/Contents/PlugIns/VoiceInkTests.xctest"
test -d "$app/Contents/XPCServices/VoiceInkRefineXPC.xpc"
codesign --verify --deep --strict "$app"
lipo -verify_arch arm64 "$app/Contents/MacOS/VoiceInk"
read_info() { plutil -extract "$1" raw -o - "$app/Contents/Info.plist"; }
test "$(read_info CFBundleVersion)" = "$NUMBER"
test "$(read_info CFBundleShortVersionString)" = "${TAG#v}"
test "$(read_info SUPublicEDKey)" = "$(cat expected-key)"
test "$(read_info SUFeedURL)" = 'https://github.com/GdUniverse/VoiceInk/releases/latest/download/appcast.xml'
test "$(read_info SUSignedFeedFailureExpirationInterval)" = 0
for flag in SURequireSignedFeed SURequireFeedBundleIdentifier SUVerifyUpdateBeforeExtraction SUEnableAutomaticChecks SUAutomaticallyUpdate; do
  test "$(read_info "$flag")" = true
done
for flag in SUAllowsPackageUpdates SUEnableInstallerLauncherService SUAllowsKeyRotationBeforeExtraction; do
  test "$(read_info "$flag")" = false
done
bash tools.sh
export SPARKLE_TOOL="$PWD/tools/bin/sign_update"
node --test tests/sign.test.mjs
node isolation/verify-sparkle.mjs "$app" "$PWD/tools/bin"
