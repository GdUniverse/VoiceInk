#!/bin/bash
# 在无密钥 macOS Runner 分阶段构建。正式 ZIP 在开启测试宿主前生成，
# 测试成功并确认工作树未变后，才允许收集源码和第三方许可。
set -euo pipefail
[[ "$RUNNER_ENVIRONMENT" = github-hosted && "$RUNNER_OS" = macOS ]]
dd="$RUNNER_TEMP/DerivedData"
config="$RUNNER_TEMP/config"
(
case "$1" in
  prepare)
    git clone -q --branch candidate candidate/source.bundle source
    test "$(git -C source rev-parse HEAD)" = "$(jq -r .commit candidate/meta.json)"
    mkdir out
    (cd source && bash Tests/Fork/verify-configuration.sh)
    ./prepare.sh
    ;;
  build)
    (cd source && scripts/build-fork.sh build "$NUMBER" "$dd" "$config")
    app="$dd/Build/Products/Release/VoiceInk.app"
    ditto -c -k --keepParent "$app" out/VoiceInk.zip
    ;;
  test)
    (cd source && scripts/build-fork.sh test "$NUMBER" "$dd" "$config")
    git -C source diff --exit-code
    ;;
  package)
    bash package-source.sh source "$dd" out "$HOME/VoiceInk-Dependencies/whisper.cpp"
    ;;
  *)
    echo "未知构建阶段" >&2
    exit 2
    ;;
esac
) 2>&1 | awk '
  /^(SwiftCompile |CompileC |CompileMetalFile )/ {
    if (++n % 100 == 1) print "已处理编译步骤", n
    next
  }
  /error:|failed|passed|^Test |^\*\*|^汇集|^Xcode|^Swift version/ {print substr($0,1,800)}
  { tail[NR % 35] = substr($0,1,800) }
  END {for (i=NR-34; i<=NR; ++i) if (i>0) print tail[i % 35]}
'
