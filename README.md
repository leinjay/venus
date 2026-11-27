# Venus Tools iOS 原型

这是一个以 SwiftUI 编写的 iPhone + Apple Watch 多工具应用，当前提供任务、录音分析和设置页签；页面沿用 Venus 的视觉风格。

## 需求文档

- [工具目录与组织约定](docs/tools/README.md)：各工具的需求入口，以及后续按工具组织代码的目录规则。
- [任务提醒工具需求](docs/tools/reminders.md)：第一个完整工具的需求，统一编辑页支持文字/语音/图片 AI 对话与属性表单，对话和今日总结所用模型可配置；另含任务完成状态、查找过滤、依赖图、系统通知与 Apple Watch。
- [任务模块开发记录](docs/development/task-module.md)：早期实现和安装记录。

需求文档描述后续目标；下方“当前实现”与“当前限制”描述现有代码，两者不代表相同的实现进度。设置与文字模型引用已接入；具体边界见 [设置实现](docs/development/model-settings.md)。

## 打开项目

1. 在装有 Xcode 和 Go 1.26.11 或更新版本的 Mac 上，从仓库根目录运行 `sh scripts/prepare_gpt_proxy.sh`，再打开 VenusTools.xcodeproj。代理依赖更新后重新运行此命令。
2. 选择 VenusTools scheme 和 iPhone Simulator。
3. 点击 Run 运行 iPhone 应用。
4. 若要预览 Apple Watch 端，在 Xcode 中选择配对的 Watch Simulator；先运行 iPhone 应用以同步演示提醒。

项目使用 SwiftUI 和 WatchConnectivity，目标为 iOS 17 与 watchOS 10。构建前通过 `ALIYUN_API_KEY`、`ALIYUN_API_KEY_CSV` 或现有的百炼 CSV 配置凭据。iPhone 构建会打包百炼配置，识别模型运行在云端。真机运行需配置 Apple 开发者签名。

GPT 的内置 Clash 订阅在本机构建时从私有文件 `VenusTools/iOS/Resources/GPTProxySubscription.txt` 打包，GitHub Actions 也可从仓库 Secret `GPT_PROXY_SUBSCRIPTION_URL` 读取。安装后在「设置 → GPT」可切换到自定义 HTTPS 订阅，从日本、美国、新加坡中选择候选地区，然后测试代理和 OpenAI API Key。对话中可打开「GPT 参数」，调整模型、推理程度、流式回复、输出上限和超时。设置页中的 VPN 流量和到期时间来自订阅服务；GPT API 限额来自最近一次响应，账户余额可从账单页查看。

若当前没有 Mac，也可在浏览器中直接打开 Preview/index.html 查看并交互浏览四个 iPhone 页面。

## GitHub Actions 云端构建

仓库包含 `.github/workflows/build.yml`。推送到 `main`、`master`、`codex/task-module` 或 `feat/gpt`、创建 Pull Request，或在 Actions 中手动运行 `Build iOS package`，都会使用 macOS runner 构建 iPhone 应用和 Apple Watch 配套应用。工作流只构建设备包，不构建 iOS 模拟器包。构建完成后，在该次 Actions 运行的 Artifacts 区域选择：

- `VenusTools-iPhone-only-unsigned-ipa`：手机安装入口，内含 `VenusTools-iPhone-only-unsigned.ipa`，供 AltServer / AltStore 重新签名；已移除 Watch 子包。
- `VenusTools-iPhone-Watch-unsigned-ipa`：完整手机与手表配套包，内含 `VenusTools-iPhone-Watch-unsigned.ipa`，供社区 iLoader Watch 分支尝试签名安装；不作为 AltServer 安装入口。
两份 IPA 都未签名，不能直接安装。包含 Watch 的旧包存在用户反馈的 AltServer 崩溃，本次拆包尚未实测 AltServer 安装。手表开发版可使用 Mac + Xcode 统一签名并运行；Windows 实验性安装步骤及功能约定见 [Venus Watch 精简版与 Windows 安装](docs/development/watch-companion.md)。只安装手机版仍可使用系统通知镜像，手表任务列表与完成操作需安装配套应用。

## 当前实现

- 设置：任务对话、录音分析和会议流程共用对话模型选择，今日总结可独立切换；GPT 对话和连接测试通过内置代理发送，任务语音使用百炼短音频识别。
- 录音：主页沿用录音、搜索、筛选和补录交互。详情提供转写、分析、会议流程三个页签。Watch 录音结束后经 WatchConnectivity 回传。
- 任务：独立新建/编辑页（AI 对话与属性表单）、完整任务属性、本地草稿与版本、列表/网格、查找过滤、详情/依赖图、回收站、今日助手和系统通知；Watch 精简版查看待办、今日任务、最近完成及概要，支持手动同步和离线缓存。

任务模块位于 `VenusTools/Tools/task/`，新版 iPhone 录音位于 `VenusTools/Tools/audiov2/`，继续复用 `VenusTools/Tools/audio/` 中的共享数据、录音活动和 Watch 实现。公共模型服务位于 `VenusTools/iOS/AI/`，通用音频处理位于 `VenusTools/iOS/Media/`，主题、基础组件和聊天展示分别位于 `VenusTools/Shared/` 下。详见 [代码结构与重构边界](docs/development/code-structure.md)。

## 录音转写与会议分析

录音时原始文件持续写盘，约每 8～12 秒另存分段缓存。暂停后把待转写的音频上传至百炼临时存储，由 `qwen-audio-3.1-asr-flash-filetrans` 识别。补录时只上传新增音频和尾部短样本，用「人声样本融合方案」沿用原录音中的说话人标签。转写页显示进度、录音信息、时间轴和说话人统计。可点击时间轴播放原录音。

分析对话和会议流程使用带说话人及起止时间的转写。可以从会议材料中生成流程图和建议任务，按需添加到任务列表。会议中提到的期限保存在任务正文，任务的提醒时间可在任务中设置。

图片继续使用本机 OCR。长时间录音、后台恢复和 Watch 实机同步需在真机验证。
