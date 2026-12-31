#!/bin/bash
# 使用上游本地签名约定编译独立的定制版，不替换下载目录或应用程序中的软件。
# 参数为 build、test 或 build-for-testing，随后是构建号、独立派生目录和配置目录。
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ $# != 4 ]]; then echo '需要操作、构建号、派生目录和配置目录' >&2; exit 2; fi
options=()
case "$1" in
    build) ;;
    test|build-for-testing)
        options+=(ENABLE_TESTABILITY=YES -only-testing:VoiceInkTests)
        ;;
    *) echo '未知构建操作' >&2; exit 2 ;;
esac
make check setup
scripts/configure-fork.sh "$4" "$2"
# 不允许 Xcode 自行将依赖升级到锁定文件以外的版本。插件和宏只在无密钥构建环境使用。
xcodebuild -project VoiceInk.xcodeproj -scheme VoiceInk -configuration Release \
    -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath "$3" \
    -disableAutomaticPackageResolution -skipPackagePluginValidation -skipMacroValidation \
    -xcconfig "$4/Fork.xcconfig" CODE_SIGN_IDENTITY=- CODE_SIGNING_REQUIRED=NO \
    CODE_SIGNING_ALLOWED=YES DEVELOPMENT_TEAM="" \
    CODE_SIGN_ENTITLEMENTS="$PWD/VoiceInk/VoiceInk.local.entitlements" \
    "${options[@]+"${options[@]}"}" "$1"
