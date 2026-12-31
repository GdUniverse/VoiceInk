# VoiceInk — GdUniverse Edition

**修改日期 2027-01-01** · **维护者 [GdUniverse](https://github.com/GdUniverse)** · [2.31 · Build 231 已发布](https://github.com/GdUniverse/VoiceInk/releases/tag/local-v2.31-b231)

感谢 [Prakash Joshi Pax](https://github.com/Beingpax) 和贡献者开发并开源 [VoiceInk](https://github.com/Beingpax/VoiceInk)。此分支用于独立维护的非官方定制版，与原作者及其团队无官方关联。可访问[原项目官网](https://tryvoiceink.com)或[购买官方许可支持作者](https://tryvoiceink.com/buy)。

[中文使用说明](https://github.com/GdUniverse/VoiceInk/blob/automation/README.md) · [English guide](https://github.com/GdUniverse/VoiceInk/blob/automation/README.en.md) · [定制版 Releases](https://github.com/GdUniverse/VoiceInk/releases) · [发布工作流](https://github.com/GdUniverse/VoiceInk/actions/workflows/release.yml)

## 本次修改

在上游正式版的本地构建模式上，定制功能由 `LOCAL_BUILD` 和 `FORK_BUILD` 共同启用。官方版使用官方更新与 CloudKit，普通本地构建保留上游原有行为。定制版单独提供以下功能。

- **应用内更新。** Sparkle 固定从本仓库的正式 Release 获取 `appcast.xml`，内置定制版公钥，要求清单签名和安装包解压前验签。自动检查和自动下载安装默认开启，尊重既有偏好，可在设置中关闭。保留手动检查，后台下载后在正常退出时安装。需重启的安装等待录音、转录、助手及历史任务结束。
- **文件夹词典同步。** 用户在设置中主动选择个人 iCloud Drive 或其他同步客户端提供的本地目录，预览后确认。仅同步自定义词汇与替换规则，本地 SwiftData 数据库继续独立使用。每台设备写入自己的 JSON，按词条版本合并离线编辑、保留删除标记并提供冲突处理。关闭同步保留两端数据。
- **配置与测试。** 增加定制版构建设置、更新保护、词典合并、文件同步与设置界面相关测试。开发验证、首版正式发布和真实多设备云盘验证分别记录，具体结果请以对应版本说明为准。

## 2027-01-01 验证记录

[云端构建和测试](https://github.com/GdUniverse/VoiceInk/actions/runs/53023363421)通过后，GitHub 托管 ARM64 运行器曾因容量不足取消验收。核对并复用同一构建包后，[独立验收与发布](https://github.com/GdUniverse/VoiceInk/actions/runs/53033948428)已完成。隔离宿主实际执行了拒绝篡改、退出安装和重启完整应用副本的测试，保留合成偏好。词典与本地三库通过独立重开测试。尚未在多台真实 Mac 之间验证云盘同步。

## 安装与数据边界

首次需从本仓库 Releases 下载应用 ZIP，解压并将 `VoiceInk.app` 移入「应用程序」。面向运行 macOS 15 及以上的 Apple Silicon Mac。沿用原应用标识，切换版本前请备份数据并退出旧版。应用使用 ad-hoc 签名，缺少 Apple Developer ID 签名及公证。首次打开请核对下载来源，必要时参考 [Apple 安全指南](https://support.apple.com/zh-cn/102445)。

词典文件为可读 JSON，请选择可信目录。同步功能不包含录音、历史、统计、API 密钥、模型或其他设置，也不向 GitHub 或维护者发送词典。跨设备传输由用户选择的云盘处理。最近同步时间只反映本地目录合并结果。

## 代码与许可

[main](https://github.com/GdUniverse/VoiceInk/tree/main) 跟踪上游，[gduniverse](https://github.com/GdUniverse/VoiceInk/tree/gduniverse) 保存定制源码，[automation](https://github.com/GdUniverse/VoiceInk/tree/automation) 维护发布流程。正式发行按上游稳定版本跟进并使用独立构建号。核对安装包时以相应 Release 提供的完整源码、变更和构建说明为准。

原作和本版修改遵循 [GNU GPLv3](https://www.gnu.org/licenses/gpl-3.0.html)。保留原作者及贡献者的版权与许可声明。Sparkle、whisper.cpp、FluidAudio 等依赖及模型各有许可，参见[上游致谢](README.md#acknowledgments)和对应版本的第三方声明。

## 从发布源码编译

在 Apple Silicon Mac 上安装带 Metal 编译器的 Xcode 27（Xcode 26.6 不能正确处理本版 Cohere Metal 资源）、CMake 和 Git。每个发布版本附带对应源码和第三方许可，对应源码包内的 `automation/whisper.ref` 固定了本次构建的 Whisper 修订。在全新环境中先运行自动化分支的 `prepare.sh` 准备 Whisper；已有同版本框架时直接在定制源码根目录运行以下命令，将 231 换成所需构建号。

```bash
scripts/build-fork.sh build 231 "$PWD/.local-build" "$PWD/.local-build/config"
```

输出为 `.local-build/Build/Products/Release/VoiceInk.app`。自用编译不需要私钥。自行修改的构建如需保留改动，请关闭自动更新，以免之后更新至本仓库的公开版本。普通 `make local` 使用原项目的本地编译设置。仅在独立测试用户或一次性运行器中运行 `test`，它将启动带有正式应用标识的测试宿主。
