#!/bin/bash
# 在独立 macOS Runner 中准备工具链和固定版本的 Whisper，不读取任何签名凭据。
set -euo pipefail
xcodebuild -version
swift --version
if ! xcrun metal -v >/dev/null 2>&1; then
  xcodebuild -downloadComponent MetalToolchain
fi
for sdk in macosx iphoneos xros appletvos; do xcrun --sdk "$sdk" --show-sdk-path; done
mkdir -p "$HOME/Downloads"
revision=$(cat whisper.ref)
folder="$HOME/VoiceInk-Dependencies/whisper.cpp"
git init -q "$folder"
git -C "$folder" fetch --depth 1 https://github.com/ggml-org/whisper.cpp "$revision"
git -C "$folder" checkout --detach FETCH_HEAD
# 先构建框架，防止上游 Makefile 对已固定的依赖执行 git pull。
(cd "$folder" && ./build-xcframework.sh)
test -d "$folder/build-apple/whisper.xcframework"
