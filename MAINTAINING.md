# GdUniverse Edition 维护手册

## 发布与恢复

默认分支 `automation` 每天 UTC 01:23、07:23、13:23、19:23 检查一次，也可在 [VoiceInk Edition](https://github.com/GdUniverse/VoiceInk/actions/workflows/release.yml) 选择此分支点 **Run workflow**。执行可能排队或延迟。[GitHub 的定时工作流规则](https://docs.github.com/en/actions/reference/workflows-and-actions/events-that-trigger-workflows#schedule)规定，公开仓库 60 天无活动会停用定时任务。重新启用后手动运行一次即可补办，不提交无意义的保活改动。

1. `main` 仅快进到 Beingpax 的 main。上游工作流发生变化时先检查来源、事件、权限和内容，核实后由维护者快进镜像。不要给定时任务添加个人令牌。
2. `gduniverse` 只合并正式版实际标签。Actions 的候选阶段直接操作 Git 对象，临时合并不改定制分支。版本、合并、签名、构建及测试失败信息可在对应 Actions 任务和摘要中查看。通知由个人 GitHub 设置控制。
3. 只有通过无密钥构建、测试及签名验证的候选才会进入定制分支。上传到草稿后回读四个附件，内容一致才公开。若分支已推进但上传失败，核实同名草稿与源提交一致后重跑。若草稿引用旧提交，先单独核对、处理这份未发布草稿，再恢复发布。不得覆盖正式版。
4. 没有新的上游正式版时，合入 `gduniverse` 的修改也能发布修订版。按上一次**成功发布**的源码判断是否需要构建。仅修改本分支的说明不会触发应用重新发布。
5. 发布后从公开地址回读 `appcast.xml` 与 `VoiceInk.zip`，对照本次签名和构建号。发现故障先停止后续签发，保留此前的正常版本，必要时在 GitHub 将此前正常版本重新设为 Latest。已安装的用户应通过更高构建号的修复版升级，不分发降级更新。

## 合并冲突

在独立工作区把个人仓库命名为 origin，上游命名为 upstream。以下示例中的版本应换成失败摘要中的正式标签。

```bash
git fetch origin gduniverse
git fetch upstream tag v2.31
git switch -c fix/merge-v2.31 origin/gduniverse
git merge --no-ff v2.31
git diff --name-only --diff-filter=U
```

逐项比较上游改动和本版功能。保留上游的新逻辑，并继续核对更新委托、词典入口、数据兼容、依赖、权限与测试。遇到上游新增的工作流，应避免在定制源码中启用。解决后仅暂存相关路径并提交合并。不要强推、变基长期分支、选用全局 ours/theirs 或把正式合并压缩为一个丢失上游祖先的提交。

功能开发从 `origin/gduniverse` 创建 `feature/*`，修复使用 `fix/*`。在独立测试用户中按定制分支 FORK.md 编译，运行 `scripts/build-fork.sh test`，参数同构建命令。确认测试和功能后将临时分支正常合并回 `gduniverse`，在 automation 触发发布。与定时任务并发时，发现基准提交变化的旧候选会被拒绝。

## 信任边界

只有受保护的 `automation` 可以使用 sparkle-release 环境。所有工作流修改都要检查私钥使用范围、外部 Action 版本、下载地址与工具来源。上游正式代码和依赖仍属信任基础，自动测试无法排除全部供应链风险。上游构建脚本、插件、权限、依赖来源或更新模块变化被拦截时在临时分支评估。SwiftPM 预编译组件发生变化还需更新对应源码和许可收集规则。

应用验证公钥在定制分支的 release/ForkPublicKey.txt 和本分支的 expected-key，两者必须一致。密钥账户 GdUniverse-VoiceInk-Releases 保存在维护者 Mac 登录钥匙串中。仅将匹配的私钥通过标准输入交给 GitHub 环境密钥 SPARKLE_EDDSA_KEY。签名工具取自 Sparkle 官方发布包，sparkle.check 对应官方 2.11.2 SwiftPM 清单的校验值。更换工具时一起复核版本、包锁、签名策略和升级测试。

- GitHub 密钥丢失时，先用本机公钥比对，确认配对后从钥匙串重新配置受限环境。
- 钥匙串副本丢失时，GitHub 无法回读已有私钥。保护仍有效的云端副本并安排可信的人工迁移。
- 怀疑泄露时立即停用工作流，撤销环境密钥和相关会话，核查异常运行与附件，发布安全通告。私钥泄露或全部丢失时应建立新信任根，指导用户从经核实的公开来源手动换装。本版不关闭验签以恢复更新。

真实用户数据、用户的云盘目录以及正在使用的 VoiceInk 不参与测试。测试用临时签名与生产签名隔离。
