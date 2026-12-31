#!/bin/bash
# 在隔离目录核对发布和测试使用的生成配置，防止官方源或错误构建号混入。
set -euo pipefail
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
scripts/configure-fork.sh "$tmp" 137
test "$(plutil -extract SUFeedURL raw "$tmp/Info.plist")" = https://github.com/GdUniverse/VoiceInk/releases/latest/download/appcast.xml
test "$(plutil -extract SUPublicEDKey raw "$tmp/Info.plist")" = "$(cat release/ForkPublicKey.txt)"
for key in SURequireFeedBundleIdentifier SURequireSignedFeed SUVerifyUpdateBeforeExtraction SUEnableAutomaticChecks SUAutomaticallyUpdate; do
    test "$(plutil -extract "$key" raw "$tmp/Info.plist")" = true
done
grep -qx 'CURRENT_PROJECT_VERSION = 137' "$tmp/Fork.xcconfig"
if scripts/configure-fork.sh "$tmp" '0'; then exit 1; fi
