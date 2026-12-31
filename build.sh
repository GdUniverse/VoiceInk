#!/bin/bash
# 无密钥一次性 Runner。先复制不带测试宿主的正式构建，再运行带测试的完整配置。
set -euo pipefail
[[ "$RUNNER_ENVIRONMENT" = github-hosted && "$RUNNER_OS" = macOS ]]
git clone -q --branch candidate candidate/source.bundle source
test "$(git -C source rev-parse HEAD)" = "$(jq -r .commit candidate/meta.json)"
dd="$RUNNER_TEMP/DerivedData"
config="$RUNNER_TEMP/config"
mkdir out
./prepare.sh
(
  cd source
  bash Tests/Fork/verify-configuration.sh
  scripts/build-fork.sh build "$NUMBER" "$dd" "$config"
)
app="$dd/Build/Products/Release/VoiceInk.app"
ditto -c -k --keepParent "$app" out/VoiceInk.zip
(cd source && scripts/build-fork.sh test "$NUMBER" "$dd" "$config")
git -C source diff --exit-code
bash package-source.sh source "$dd" out "$HOME/VoiceInk-Dependencies/whisper.cpp"
