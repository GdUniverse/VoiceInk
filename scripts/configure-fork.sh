#!/bin/bash
# 从上游配置派生定制版 Release 与测试用的 plist 和 xcconfig。
# 传入独立的生成目录和正整数构建号，不修改原始配置，不接收私钥。
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ $# != 2 || ! $2 =~ ^[1-9][0-9]*$ ]]; then
    echo '需要输出目录和正整数构建号' >&2
    exit 2
fi
mkdir -p "$1"
directory=$(cd "$1" && pwd)
info="$directory/Info.plist"
cp VoiceInk/Info.plist "$info"
plutil -replace SUFeedURL -string 'https://github.com/GdUniverse/VoiceInk/releases/latest/download/appcast.xml' "$info"
plutil -replace SUPublicEDKey -string "$(cat release/ForkPublicKey.txt)" "$info"
for key in SUEnableAutomaticChecks SUAutomaticallyUpdate SUVerifyUpdateBeforeExtraction SURequireSignedFeed SURequireFeedBundleIdentifier; do
    plutil -replace "$key" -bool YES "$info"
done
for key in SUAllowsKeyRotationBeforeExtraction SUAllowsPackageUpdates SUEnableInstallerLauncherService; do
    plutil -replace "$key" -bool NO "$info"
done
plutil -replace SUSignedFeedFailureExpirationInterval -integer 0 "$info"
plutil -replace SUScheduledCheckInterval -integer 14400 "$info"
plutil -lint "$info"
# 只替换主应用目标的 plist，避免全局覆盖 XPC 和 SwiftPM 目标。
cat > "$directory/Fork.xcconfig" <<SETTINGS
#include "$PWD/LocalBuild.xcconfig"
VOICEINK_INFO_PLIST = $info
SWIFT_ACTIVE_COMPILATION_CONDITIONS = \$(inherited) LOCAL_BUILD FORK_BUILD
CURRENT_PROJECT_VERSION = $2
SETTINGS
