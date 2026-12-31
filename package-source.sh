#!/bin/bash
# 按构建实际使用的 Git 工作树、DerivedData、输出目录及 whisper.cpp 路径，
# 汇集源码、第三方声明与完整 GPLv3。只读检出目录，在独立暂存区打包。
set -euo pipefail
export COPYFILE_DISABLE=1
if [[ $# != 4 ]]; then
    echo "用法：package-source.sh 源码目录 DerivedData 输出目录 whisper.cpp目录" >&2
    exit 2
fi
automation=$(cd "$(dirname "$0")" && pwd)
project=$(cd "$1" && pwd)
packages=$(cd "$2/SourcePackages" && pwd)
mkdir -p "$3"
output=$(cd "$3" && pwd)
whisper=$(cd "$4" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
source_dir="$work/VoiceInk-Source"
dependencies="$source_dir/Dependencies"
licenses="$work/Licenses"
mkdir -p "$dependencies" "$licenses"

# 只提取 Git 索引中的文件。递归包含 MLX 等实际检出的子模块，
# 禁止将本地忽略的构建缓存、账户资料或 Git 远程配置带入压缩包。
copy_checkout() {
    local repo=$1 destination=$2
    if [[ -f "$repo/.gitmodules" ]]; then
        git -C "$repo" submodule status --recursive > "$work/submodules"
        if grep -q '^[^ ]' "$work/submodules"; then
            echo "子模块未检出或版本不匹配：$repo" >&2
            exit 1
        fi
    fi
    mkdir -p "$destination"
    git -C "$repo" ls-files --recurse-submodules -z |
        tar -C "$repo" -cf - --null -T - |
        tar -C "$destination" -xf -
}

# 以已解析的目标 URL 限定二进制组件。URL 或版本变更时需先核对新来源。
# 只下载已核实的上游发布提交，归档不会在本任务中被编译或执行。
fetch_source() {
    local repo=$1 revision=$2 folder="$dependencies/${1##*/}"
    echo "汇集 $repo 对应源码"
    mkdir "$folder"
    # 下载失败时只重试一次。先写完整文件，避免把重试数据拼进解压流。
    curl --fail --silent --show-error --proto '=https' --max-time 900 \
        --retry 1 --retry-all-errors --output "$work/component.tar.gz" \
        "https://codeload.github.com/$repo/tar.gz/$revision"
    tar -C "$folder" -xzf "$work/component.tar.gz" --strip-components 1
    test -s "$folder/LICENSE"
    printf 'https://github.com/%s/tree/%s\n' "$repo" "$revision" >> "$source_dir/SOURCES.txt"
}

copy_checkout "$project" "$source_dir/VoiceInk"
copy_checkout "$automation" "$source_dir/automation"
cp "$automation/LICENSE" "$source_dir/LICENSE"
cp "$automation/LICENSE" "$licenses/LICENSE"
cp "$automation/package-source.sh" "$source_dir/automation/"
lock="$source_dir/VoiceInk/VoiceInk.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
state="$packages/workspace-state.json"
if [[ $(git -C "$whisper" rev-parse HEAD) != "$(cat "$automation/whisper.ref")" ]]; then
    echo "whisper.cpp 与构建指定版本不符" >&2
    exit 1
fi
copy_checkout "$whisper" "$dependencies/whisper.cpp"
cat > "$source_dir/SOURCES.txt" <<'SOURCES'
VoiceInk 目录包含应用源码、定制变更说明和构建配置。automation 目录包含发布流程。
VoiceInk and its modifications are licensed under GNU GPLv3. See LICENSE and VoiceInk/FORK.md.
Dependencies 中的 Swift 包对应 Xcode 工程的 Package.resolved，包含检出的子模块。
whisper.cpp 对应 automation/whisper.ref，Silero VAD 对应随应用提供的 v5.1.2 模型。
CTranscribe 对应 transcribe.cpp v0.6.0，NemoTextProcessing 对应 text-processing-rs v0.3.4。
Swift packages follow Package.resolved. Additional source locations are listed below.
https://github.com/ggml-org/whisper.cpp
SOURCES

# 使用 Xcode 本次构建的实际子目录，校验锁文件和每个检出的版本。
jq -er --slurpfile lock "$lock" '
    (.object.dependencies | sort_by(.packageRef.identity)) as $deps |
    if ($deps | map([.packageRef.identity,.state.checkoutState.revision])) !=
       ($lock[0].pins | sort_by(.identity) | map([.identity,.state.revision]))
    then error("SwiftPM 检出版本与 Package.resolved 不一致")
    else $deps[] | [.subpath,.state.checkoutState.revision] | @tsv end
' "$state" > "$work/checkouts"
while IFS=$'\t' read -r directory revision; do
    [[ "$directory" != */* && "$directory" != .* ]] || exit 1
    checkout="$packages/checkouts/$directory"
    if [[ $(git -C "$checkout" rev-parse HEAD) != "$revision" ]]; then
        echo "SwiftPM 检出目录版本不匹配：$directory" >&2
        exit 1
    fi
    copy_checkout "$checkout" "$dependencies/$directory"
done < "$work/checkouts"

# Sparkle 的 SwiftPM 仓库已经包含实现。另两个包的预编译目标来自独立项目。
jq -er '.object.artifacts[].source.url' "$state" | LC_ALL=C sort > "$work/artifacts"
cat > "$work/expected" <<'URLS'
https://github.com/FluidInference/text-processing-rs/releases/download/v0.3.4/NemoTextProcessing.xcframework.zip
https://github.com/handy-computer/transcribe.cpp/releases/download/v0.6.0/TranscribeCpp.xcframework.zip
https://github.com/sparkle-project/Sparkle/releases/download/2.11.2/Sparkle-for-Swift-Package-Manager.zip
URLS
if ! diff -u "$work/expected" "$work/artifacts"; then
    echo "预编译组件发生变化，需重新核实对应源码后发布" >&2
    exit 1
fi
test -s "$source_dir/VoiceInk/VoiceInk/Resources/models/ggml-silero-v5.1.2.bin"
fetch_source handy-computer/transcribe.cpp fcdf11ce393741db1bf7a84c9d3b6d74c6684866
fetch_source FluidInference/text-processing-rs 2e0856474b82fd0a8b6f8d1820639b999331c7fe
fetch_source snakers4/silero-vad 6478567951ae5c9979ad7b234185b5515f4be7a1

# 保留声明的相对路径，避免同名 LICENSE 覆盖。上游 LICENSE 仅含前言，
# 单独附上完整的 GPLv3 和定制版变更说明。
cp "$source_dir/SOURCES.txt" "$licenses/"
cp "$source_dir/VoiceInk/FORK.md" "$licenses/"
(
    cd "$source_dir"
    # 只取声明文件，排除 Sparkle 文件名带 license 的 DMG 测试样本。
    find Dependencies -type f \( -iname 'license*' -o -iname '*-license*' -o -iname 'licence*' \
        -o -iname 'notice*' -o -iname 'copying*' -o -iname 'copyright' -o -iname 'copyright.*' \
        -o -iname 'acknowledgement*' \) -print0 |
        tar -cf - --null -T - | tar -C "$licenses" -xf -
)
for dependency in "$dependencies"/*; do
    if [[ ! -d "$licenses/Dependencies/${dependency##*/}" ]]; then
        echo "缺少第三方许可声明：${dependency##*/}" >&2
        exit 1
    fi
done

# 保留符号链接和可执行位，先在暂存目录生成新 ZIP，防止混入上次构建内容。
cd "$work"
for folder in VoiceInk-Source Licenses; do
    zip -qryX "$folder.zip" "$folder"
    if [[ $(stat -f '%z' "$folder.zip") -ge 2000000000 ]]; then
        echo "$folder.zip 达到或超过 2 GB" >&2
        exit 1
    fi
done
mv VoiceInk-Source.zip Licenses.zip "$output/"
