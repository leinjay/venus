# Venus Tools iOS 原型

这是一个以 SwiftUI 编写的 iPhone + Apple Watch 多工具应用。iPhone 底栏依次为庶务、拾音、AI 助手、视角和四隅。点任一首页右上角的圆形头像打开设置，关闭后回到原页。

首次打开可以直接离线使用，也可以登录 Venus Remotes。登录并确认账号后，任务、录音和常用偏好会在保存后同步，离线更改在重连时补传。[视角](VenusTools/Tools/perspective/requirements.md)共用该账号，提供期刊、英语训练、书架、资源、反馈和原生 AI 助手。可在「设置 → Venus Remotes」查看状态、立即同步或退出。[同步范围、冲突处理与 Manager 安装](docs/development/venus-remote.md)

## 需求文档

- [工具目录与组织约定](docs/tools/README.md)：各工具的需求入口，以及后续按工具组织代码的目录规则。
- [任务提醒工具需求](docs/tools/reminders.md)：第一个完整工具的需求，统一编辑页支持文字/语音/图片 AI 对话与属性表单，对话和今日总结所用模型可配置；另含任务完成状态、查找过滤、依赖图、系统通知与 Apple Watch。
- [任务模块开发记录](docs/development/task-module.md)：早期实现和安装记录。

需求文档描述后续目标；下方“当前实现”与“当前限制”描述现有代码，两者不代表相同的实现进度。设置与文字模型引用已接入；具体边界见 [设置实现](docs/development/model-settings.md)。

## 打开项目

1. 从对应提交的 GitHub Actions 运行下载 `VenusGPTProxy-iOS-arm64`，将其中的 `VenusGPTProxy.xcframework.zip` 解压到 `build/gpt-proxy/`，再打开 VenusTools.xcodeproj。使用这个预编译框架时，本机只需 Xcode。也可以用 Go 1.26.11 或更新版本在仓库根目录运行 `sh scripts/prepare_gpt_proxy.sh ios/arm64` 自行生成真机框架。
2. 选择 VenusTools scheme 和连接的 iPhone。若要使用 iPhone Simulator，在本机运行 `sh scripts/prepare_gpt_proxy.sh` 生成包含模拟器架构的框架。
3. 点击 Run 运行 iPhone 应用。
4. 若要预览 Apple Watch 端，在 Xcode 中选择配对的 Watch Simulator；先运行 iPhone 应用以同步演示提醒。

项目使用 SwiftUI 和 WatchConnectivity，目标为 iOS 17 与 watchOS 10。构建无需配置百炼密钥，真机运行需配置 Apple 开发者签名。

打开「设置 → 阿里云」，只需输入百炼北京地域的 API Key 并点「保存 API Key」。可点「测试阿里云」检查连接。应用自动使用[北京地域的 DashScope 通用接口](https://help.aliyun.com/zh/model-studio/base-url)。从内置密钥的旧版升级时，只需填写原 CSV 的 `apiKey`。密钥保存在本机钥匙串，供百炼对话、联网搜索、语音输入和录音转写共用。可在同一页更换或移除密钥、调整请求参数和查看用量。

在登录页可以通过 Apple 登录或退出登录。登录状态与授权姓名保存在当前设备的钥匙串。同步和在线阅读需要登录 Venus Remotes。VenusTools 默认启用 `VENUS_SIGN_IN_WITH_APPLE`，签名团队需为 Venus App ID 开通 Sign in with Apple。使用个人团队签名时，将该设置改为 `NO`。 [Apple 签名配置](https://developer.apple.com/help/account/capabilities/about-sign-in-with-apple/)

「设置 → GPT」分为「代理订阅」和「GPT」。订阅地址的构建预填值来自本机私有文件 `VenusTools/iOS/Resources/GPTCustomProxySubscription.txt` 或 GitHub Actions 的 `GPT_PROXY_SUBSCRIPTION_URL` Secret。手机上保存的地址优先，下次打开仍可编辑。日本、美国、新加坡和德国都可以作为候选。App 在前台每 30 秒检查节点延迟，当前节点失效或延迟达到其他可用节点平均值的两倍时会切换。

GPT 标签管理 API Key、流式回复、输出上限、超时和测试。代理可用时，对话从该 Key 的 OpenAI 模型列表中选择可用于对话的 GPT 模型，并按型号显示推理程度。API 限额按模型显示最近一次响应报告的余量和重置时间，账户余额可从账单页查看。VPN 流量和到期时间来自订阅服务。

若当前没有 Mac，也可在浏览器中直接打开 Preview/index.html 查看并交互浏览四个 iPhone 页面。

## GitHub Actions 云端构建

仓库包含 `.github/workflows/build.yml`。推送到 `main`、`master`、`codex/task-module` 或 `feat/gpt`、创建 Pull Request，或在 Actions 中手动运行 `Build iOS package`，都会使用 macOS runner 构建 iPhone 应用和 Apple Watch 配套应用。工作流只构建设备包，不构建 iOS 模拟器包。构建完成后，在该次 Actions 运行的 Artifacts 区域选择：

- `VenusTools-iPhone-only-unsigned-ipa`：手机安装入口，内含 `VenusTools-iPhone-only-unsigned.ipa`，供 AltServer / AltStore 重新签名；已移除 Watch 子包。
- `VenusTools-iPhone-Watch-unsigned-ipa`：完整手机与手表配套包，内含 `VenusTools-iPhone-Watch-unsigned.ipa`，供社区 iLoader Watch 分支尝试签名安装；不作为 AltServer 安装入口。
两份 IPA 都未签名，不能直接安装。包含 Watch 的旧包存在用户反馈的 AltServer 崩溃，本次拆包尚未实测 AltServer 安装。手表开发版可使用 Mac + Xcode 统一签名并运行；Windows 实验性安装步骤及功能约定见 [Venus Watch 精简版与 Windows 安装](docs/development/watch-companion.md)。只安装手机版仍可使用系统通知镜像，手表任务列表与完成操作需安装配套应用。

## 当前实现

- [AI 助手](VenusTools/Tools/assistant/requirements.md)有四张离线常见问题卡片，也支持图文和语音输入。中间页签的助手直接执行明确请求的操作，保留执行记录和停止按钮。
- 设置集中提供 Venus Remotes、视角个人资料和阅读入口、外观、模型、路线服务和存储管理。版本号下方显示当前安装包中最早的签名到期时间。视角账户管理仅对管理员显示。

- 设置：任务、智能查找、今日总结和录音分析各自保存对话模型与推理程度，默认使用百炼 GLM-5.4。GPT 仅用于独立配置测试，任务语音使用百炼短音频识别。
- 录音：主页沿用录音、搜索、筛选和补录交互。详情提供转写、分析、会议流程三个页签。Watch 录音结束后经 WatchConnectivity 回传。
- 任务：独立新建/编辑页（AI 对话与属性表单）、完整任务属性、本地草稿与版本、列表/网格、查找过滤、详情/依赖图、回收站、今日助手和系统通知；Watch 精简版查看待办、今日任务、最近完成及概要，支持手动同步和离线缓存。

任务模块位于 `VenusTools/Tools/task/`，新版 iPhone 录音位于 `VenusTools/Tools/audiov2/`，继续复用 `VenusTools/Tools/audio/` 中的共享数据、录音活动和 Watch 实现。公共模型服务位于 `VenusTools/iOS/AI/`，通用音频处理位于 `VenusTools/iOS/Media/`，主题、基础组件和聊天展示分别位于 `VenusTools/Shared/` 下。详见 [代码结构与重构边界](docs/development/code-structure.md)。

## 录音转写与会议分析

录音时原始文件持续写盘，约每 8～12 秒另存分段缓存。暂停后把待转写的音频上传至百炼临时存储，由 `qwen-audio-3.1-asr-flash-filetrans` 识别。补录时只上传新增音频和尾部短样本，用「人声样本融合方案」沿用原录音中的说话人标签。转写页显示进度、录音信息、时间轴和说话人统计。可点击时间轴播放原录音。

分析对话和会议流程使用带说话人及起止时间的转写。可以从会议材料中生成流程图和建议任务，按需添加到任务列表。会议中提到的期限保存在任务正文，任务的提醒时间可在任务中设置。

图片继续使用本机 OCR。长时间录音、后台恢复和 Watch 实机同步需在真机验证。
