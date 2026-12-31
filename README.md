# VoiceInk — GdUniverse Edition

[English](README.en.md) · [下载与版本记录](https://github.com/GdUniverse/VoiceInk/releases) · [定制源码](https://github.com/GdUniverse/VoiceInk/tree/gduniverse) · [原项目](https://github.com/Beingpax/VoiceInk)

[![Releases](https://img.shields.io/github/v/release/GdUniverse/VoiceInk?label=Release&color=0969da)](https://github.com/GdUniverse/VoiceInk/releases)
[![发布工作流状态](https://github.com/GdUniverse/VoiceInk/actions/workflows/release.yml/badge.svg?branch=automation)](https://github.com/GdUniverse/VoiceInk/actions/workflows/release.yml)
[![GPLv3](https://img.shields.io/badge/license-GPLv3-26734d)](https://www.gnu.org/licenses/gpl-3.0.html)

VoiceInk 是一款 macOS 语音转文字应用。感谢 [Prakash Joshi Pax](https://github.com/Beingpax) 和所有贡献者开发并开源 [VoiceInk](https://github.com/Beingpax/VoiceInk)。本版由 [GdUniverse](https://github.com/GdUniverse) 独立维护，与原作者及官方团队无隶属、合作或背书关系。欢迎前往 [VoiceInk 官网](https://tryvoiceink.com) 了解原版，或[购买官方许可支持作者](https://tryvoiceink.com/buy)。

**[下载最新版 VoiceInk.zip](https://github.com/GdUniverse/VoiceInk/releases/latest/download/VoiceInk.zip)** · Apple Silicon · macOS 15+ · [发行说明与对应源码](https://github.com/GdUniverse/VoiceInk/releases/latest)

> 首版 [2.31 · Build 231](https://github.com/GdUniverse/VoiceInk/releases/tag/local-v2.31-b231) 已通过[云端编译和测试](https://github.com/GdUniverse/VoiceInk/actions/runs/53023363421)、[隔离升级验证与签名发布](https://github.com/GdUniverse/VoiceInk/actions/runs/53033948428)。词典同步已通过隔离目录的多设备模拟，真实跨 Mac 云盘同步尚未实测。

## 选择版本

| 版本 | 安装与更新 | 词典同步 |
| --- | --- | --- |
| [官方发行版](https://tryvoiceink.com) | 官网下载安装，使用官方更新渠道和支持服务，按官方许可使用 | 官方 iCloud / CloudKit |
| [上游普通自编译版](https://github.com/Beingpax/VoiceInk/blob/main/BUILDING.md) | 自行编译，更新时重新构建 | 词典仅存在本机 |
| **GdUniverse Edition** | 从本仓库 Releases 安装，后续由 Sparkle 检查本仓库更新 | 可选个人 iCloud Drive 或其他本地同步目录 |

定制版基于上游提供的本地构建模式，不包含官方许可或官方支持。安装与更新无需编译环境、GitHub 账号或令牌、签名私钥或 Apple 开发者账号。你自行选择的云盘、模型及在线服务仍适用各自的使用条件。

## 首次安装

面向 **Apple Silicon Mac，macOS 15 或更高版本**。

1. 如已在用 VoiceInk，请先备份重要数据、完成录音和转录并退出应用。定制版沿用原有应用名称和标识，可能共用本地数据与偏好，建议只运行一个版本。原自编译版需要手动切换一次。
2. 从 [GdUniverse/VoiceInk 的正式 Release](https://github.com/GdUniverse/VoiceInk/releases) 下载应用 ZIP。选包含 `VoiceInk.app` 的附件，避开 GitHub 自动生成的 `Source code` 源码包。解压后把应用移到「应用程序」再启动。
3. 首次打开时按需授予麦克风、辅助功能等权限。应用使用 ad-hoc 签名，未经过 Apple Developer ID 签名和公证。macOS 可能阻止首次打开，更新后也可能要求重新授权。仅在确认来源可信时参考 [Apple 的安全打开指南](https://support.apple.com/zh-cn/102445)。遇到恶意软件或文件损坏警告请停止安装，切勿关闭系统安全保护。

## 应用内更新

在 **设置 → 通用** 中可手动检查更新，或分别控制自动检查与自动下载安装。两项默认开启，保留已有用户偏好。只想收到提示时可关闭自动下载安装。关闭自动检查后仍可手动检查。

- 应用运行时，Sparkle 默认约每 4 小时检查一次。更新在后台下载，正常退出时安装。主动安装需要重启时，应用会等待录音、转录、助手或历史处理任务结束。系统可能要求授权。
- 更新源固定为本仓库正式 Release 中的 `appcast.xml`。应用只内置公开验证密钥，要求更新清单和 ZIP 都有有效的 EdDSA 签名，先验签再解压。配置或签名异常时停止更新，不切换到上游渠道。Sparkle 验签不能代替首次下载时的来源核对和 Apple 公证。
- 发布跟随上游正式版，同一上游版本也可能包含新的定制修订。请以内部构建号和 Release 说明区分。安装失败时保留当前可用版本，检查网络和目录权限；如更新链失效，请查看本仓库发布说明再手动安装可信版本。

## 在多台 Mac 上同步词典

**默认关闭。** 只同步自定义词汇和词语替换规则。录音、转录历史、使用统计、API 密钥、模型和其他设置均不参与此功能。词典继续使用本地数据库，云盘不可用时仍可使用本地词典。

1. 在第一台 Mac 上打开 **设置 → 词典同步**，开启文件夹同步。用系统选择器选择个人 iCloud Drive 中的一个可信文件夹。也可尝试 OneDrive、Dropbox、坚果云等提供的本地目录，兼容性取决于同步客户端。
2. 检查预览中的本机、目录、新增、重复和冲突数量，确认后再合并。应用会在所选目录内创建 `VoiceInk Dictionary` 子目录。等云盘完成上传后，在其他 Mac 上选择**同一个父目录**，逐台预览并合并。
3. 应用启动、词典保存和检测到目录变动时会安排同步。可点「立即同步」并查看时间或错误提示。最近成功时间仅表示本机与所选目录合并成功，其他设备是否收到文件取决于云盘。
4. 离线编辑后，应用按词条合并。出现冲突时，在设置中查看候选并选择、编辑或删除。并发删除与修改的项目、会造成替换循环的规则会暂缓生效。遇到文件尚未下载、损坏或权限异常时，先检查云盘及目录，保留原文件再重试。
5. 关闭同步会保留本机和目录中的数据。更换目录需要重新预览，当前本机词典会参与新目录的合并。之前的目录不会被清空。

**隐私提示**　同步目录内的 JSON 可直接阅读，包含词典内容、设备随机标识、版本信息和用于防止旧条目重新出现的删除标记。请勿放在公开或不可信的共享目录中，也不要手动编辑、删除这些文件，或把正在使用的数据库移入云盘。同步功能只读写本机和所选目录，不向 GitHub 或维护者发送词典。所选云盘服务负责跨设备传输及存储。

## 源码与许可

- [automation](https://github.com/GdUniverse/VoiceInk/tree/automation) 是默认分支，维护发布流程和下载说明。[main](https://github.com/GdUniverse/VoiceInk/tree/main) 跟踪上游源码，[gduniverse](https://github.com/GdUniverse/VoiceInk/tree/gduniverse) 保留定制功能。上游开发分支的新提交不会直接作为正式版推送给用户。
- 查阅[定制变更说明](https://github.com/GdUniverse/VoiceInk/blob/gduniverse/FORK.md)。查找某个安装包的对应源码时，请使用同一 Release 标注的完整源码、修改记录和构建说明，分支最新内容可能已变化。
- VoiceInk 及本版修改遵循 [GNU GPLv3](https://www.gnu.org/licenses/gpl-3.0.html)。感谢 [Sparkle](https://github.com/sparkle-project/Sparkle)、[whisper.cpp](https://github.com/ggml-org/whisper.cpp)、[FluidAudio](https://github.com/FluidInference/FluidAudio) 等项目。第三方组件和模型各自保留原许可，详见[上游致谢](https://github.com/Beingpax/VoiceInk#acknowledgments)及对应版本的第三方声明。

[维护与故障恢复](MAINTAINING.md)
