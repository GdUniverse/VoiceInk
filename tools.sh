#!/bin/bash
# 独立取得 Sparkle 官方工具包。校验值取自已审查的 2.11.2 SwiftPM 清单。
set -euo pipefail
curl -fsSL --proto '=https' --proto-redir '=https' \
  https://github.com/sparkle-project/Sparkle/releases/download/2.11.2/Sparkle-for-Swift-Package-Manager.zip -o sparkle.zip
shasum -a 256 -c sparkle.check
ditto -xk sparkle.zip tools
test -x tools/bin/sign_update
