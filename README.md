# Venus Tools iOS 原型

这是一个以 SwiftUI 编写的 iPhone + Apple Watch 多工具应用，当前提供任务、录音分析和设置页签；页面沿用 Venus 的视觉风格。

## 需求文档

- [工具目录与组织约定](docs/tools/README.md)：各工具的需求入口，以及后续按工具组织代码的目录规则。
- [任务提醒工具需求](docs/tools/reminders.md)：第一个完整工具的需求，统一编辑页支持文字/语音/图片 AI 对话与属性表单，对话和今日总结所用模型可配置；另含任务完成状态、查找过滤、依赖图、系统通知与 Apple Watch。
- [任务模块开发与模型准备](docs/development/task-module.md)：首轮实现边界、固定 Qwen3 安装及手机导入步骤。

需求文档描述后续目标；下方“当前实现”与“当前限制”描述现有代码，两者不代表相同的实现进度。设置与文字模型引用已接入；具体边界见 [设置实现](docs/development/model-settings.md)。

## 打开项目

1. 在安装了 Xcode 的 Mac 上打开 VenusTools.xcodeproj。
2. 选择 VenusTools scheme 和 iPhone Simulator。
3. 点击 Run 运行 iPhone 应用。
4. 若要预览 Apple Watch 端，在 Xcode 中选择配对的 Watch Simulator；先运行 iPhone 应用以同步演示提醒。

项目使用 SwiftUI、WatchConnectivity 与固定版本的 MLX Swift 依赖，目标为 iOS 17 与 watchOS 10。Xcode 会解析运行库；Qwen3-ASR 和说话人模型由打包脚本准备并放入安装包。真机运行时需在 Xcode 中配置 Apple 开发者签名。

若当前没有 Mac，也可在浏览器中直接打开 Preview/index.html 查看并交互浏览四个 iPhone 页面。

## GitHub Actions 云端构建

仓库包含 `.github/workflows/build.yml`。推送到 `main`、`master` 或 `codex/task-module`、创建 Pull Request，或在 Actions 中手动运行 `Build iOS package`，都会使用 GitHub 提供的 macOS runner 构建 iPhone 应用和 Apple Watch 配套应用。工作流只构建设备包，不构建 iOS 模拟器包。构建完成后，在该次 Actions 运行的 Artifacts 区域选择：

- `VenusTools-iPhone-only-unsigned-ipa`：手机安装入口，内含 `VenusTools-iPhone-only-unsigned.ipa`，供 AltServer / AltStore 重新签名；已移除 Watch 子包。
- `VenusTools-iPhone-Watch-unsigned-ipa`：完整手机与手表配套包，内含 `VenusTools-iPhone-Watch-unsigned.ipa`，供社区 iLoader Watch 分支尝试签名安装；不作为 AltServer 安装入口。
两份 IPA 都未签名，不能直接安装。包含 Watch 的旧包存在用户反馈的 AltServer 崩溃，本次拆包尚未实测 AltServer 安装。手表开发版可使用 Mac + Xcode 统一签名并运行；Windows 实验性安装步骤及功能约定见 [Venus Watch 精简版与 Windows 安装](docs/development/watch-companion.md)。只安装手机版仍可使用系统通知镜像，手表任务列表与完成操作需安装配套应用。

## 当前实现

- 设置：语音转写使用内置 Qwen3-ASR；文字功能默认使用在线 DeepSeek 配置，API Key 保存在安全存储中。
- 录音分析：iPhone 与 Watch 录音、转写、分析；两端都能把新片段补录到已有录音。Watch 录音结束后通过 WatchConnectivity 自动回传，传输成功后清理 Watch 源文件。
- 任务：独立新建/编辑页（AI 对话与属性表单）、完整任务属性、本地草稿与版本、列表/网格、查找过滤、详情/依赖图、回收站、今日助手和系统通知；Watch 精简版查看待办、今日任务、最近完成及概要，支持手动同步和离线缓存。

任务模块位于 `VenusTools/Tools/Reminders/`，按 iOS、Watch、Shared 组织；本机 Qwen3 服务位于 `VenusTools/iOS/AI/`。主题与卡片样式继续使用 `VenusTools/Shared/AppTheme.swift`。

## 当前限制

录音使用内置 Qwen3-ASR 分段转写并缓存。图片使用本机 OCR。说话人区分使用 pyannote 分段与 ERes2NetV2 声纹模型；人数自动识别可能有误，20 秒转写片段内多人交替说话时，文字可能归错人。模型推理、长时间录音、通知与手表同步需要在真机验证。

## 当前模型与录音

任务可在全局和日历视角间切换，日历按所选日期展示执行记录，并沿用搜索与筛选。录音过程中音频持续写入文件，不再按时长或文件大小自动结束。

打包工作流通过 `scripts/prepare_recorder_models.py` 校验并打包 Qwen3-ASR 和 Qwen3-ForcedAligner。直接使用 Xcode 构建前也需先运行该脚本。语音转写默认使用内置 Qwen3-ASR，文字功能默认使用在线 DeepSeek 配置；请在设置中填写可用服务的 API Key。录音时约 8～12 秒分段识别，分别缓存文字与说话人区间。检测到约 3 秒的连续安静时整理文字接缝。暂停后复用已缓存的文字，并在 iPhone 真机上用 Qwen3-ForcedAligner 对齐说话人时间轴。
