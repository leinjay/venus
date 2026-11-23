# 设置与任务模型引用实现

- 分支：`codex/task-module`
- 日期：2026-10-22
- 需求入口：[设置页签与模型配置](../setting.md)。本文件记录实现、使用及验证，不包含凭据。

## 使用

当前任务对话和今日总结以文末“2026-11-23 阿里云任务模型”规则为准；下列自定义配置流程保留给其他工具及旧配置。

1. 打开底部“设置”→“模型配置”。点击“添加模型”或已有行进入独立编辑页。中文名称全局唯一；实际模型 ID 与名称分开，允许同一模型建多个参数配置。
2. 选择 iPhone 本机、局域网或第三方；外部服务填写 API 根路径、模型 ID 和密钥。接入预设不含有效密钥。保存仅写入配置，不下载、调用模型或修改工具绑定。
3. “测试配置”实际使用当前表单和固定文字，最多 60 秒，可取消；编辑后结果失效。测试完成仍需保存才成为正式配置。
4. 在“工具使用模型”或任务列表的“任务使用的模型”中选择中文名称。新建/编辑任务 AI 页也可选择对话模型；今日助手中可选总结模型。两者独立，智能查找跟随对话。
5. 使用外部配置时，在对应功能点“查看并确认发送范围”。测试、保存与导入不授权真实任务外发。改地址/参数、改绑、禁用或撤回授权会取消旧请求并丢弃失效结果；仅改名不影响引用。失败保留输入，不自动切换其他模型。
6. 删除被引用配置时，明确替换为其他文字配置或解除引用，保存为一次变更。删除配置保留任务、通知、共享权重与 Watch 数据。

## 私人博查初始化

预置名称为“博查深度求索测试”，使用第三方博查网关的 Chat Completions 兼容接口，API 根路径 `https://api.bocha.cn/v1`，模型 `deepseek-v4-flash`，默认启用流式回复。

用户提供的 Key 未进入 Git 或 IPA。私人交付目录 `D:\software-common\iLoader\PrivateSetup\` 中存有 `博查模型初始化.venusmodel` 和单独的 `导入口令.txt`，目录限制为当前 Windows 用户访问。前者为 AES-256-GCM 密文，后者为随机高熵解密口令，不在文档内展开。

将密文文件复制到 iPhone Files，在“设置→模型配置→导入加密初始化文件”选择它，输入单独口令。成功后打开“博查深度求索测试”测试并保存，再在任务功能中选它并确认该功能的发送范围。也可直接在模型编辑页手动填写 Key。导入失败不会更改原配置，导入成功也不会自动调用模型、改绑或授权。

手机凭据存储于 Keychain `WhenUnlockedThisDeviceOnly`。配置 JSON 只存随机凭据引用，Watch 不接收配置、Key 或权重。导入方案仅为本次私人初始化，无密钥导出功能；不要把私人文件和口令提交仓库或一同公开。

## 代码位置

| 内容 | 位置 |
| --- | --- |
| 设置列表、绑定、删除与初始化入口 | `VenusTools/iOS/Settings/SettingsView.swift` |
| 共用添加/编辑表单与当前表单测试 | `VenusTools/iOS/Settings/ModelConfigurationEditor.swift` |
| 配置、中文命名校验、用途和默认模板 | `VenusTools/iOS/AI/ModelConfiguration.swift` |
| schema 持久化、Keychain、绑定及授权 | `VenusTools/iOS/AI/ModelRegistry.swift` |
| 协议请求、响应与完整流式校验 | `VenusTools/iOS/AI/ModelWire.swift` |
| 用途解析、快照、取消、网络与本机路由 | `VenusTools/iOS/AI/ConfiguredModelService.swift` |
| 固定 Qwen3 资源与 MLX 执行 | `VenusTools/iOS/AI/LocalQwenService.swift` |
| Foundation 协议和校验回归 | `Tests/Models/ModelConfigurationTests.swift` |

## 验证与限制

协议测试覆盖中文名称、稳定引用身份、地址与 HTTP 边界、请求头控制字符、博查请求、Anthropic/Gemini 字段与鉴权、错误/截断响应及不完整流的拒绝。现有任务核心测试与打包回归继续运行。macOS Actions 执行 Swift 测试并编译 iPhone/Watch，两份 IPA 均未签名，需要安装工具签名；构建通过不能替代真机验收。

本次固定博查测试已实际返回 HTTP 200、有效正文“连接成功”、结束原因 stop，没有上传任务。其他提供方的真实 API、手机 Keychain、配置交互、权限、局域网 DNS/TLS、本地推理与性能仍需实机验证。

本机 Qwen3 可用准备流程沿用既有实现；完整 Qwen2-VL 视觉和 WhisperKit 未接入，两个模板禁用并标明暂不可用，不显示已下载或可调用。当前图片走明确 OCR 模式，语音走系统离线转写；外部文字模型只能收到经各功能授权的必要文字。

## 2026-10-23 语音与对话更新

语音现在也可独立绑定“音频转写兼容接口”模型。添加配置时选择该协议，填入支持 `/audio/transcriptions` 的服务根地址、模型 ID、凭据，测试并保存；在“工具使用模型→任务语音转文字”选中文名称并确认录音发送范围。此方式只需麦克风权限，不依赖 Siri；普通文字聊天配置不会出现在音频候选中。没有音频凭据时仍可明确选择系统离线识别，不自动转用另一服务。

固定音频测试使用随 iPhone 包提供的英文合成样本，不读取任务录音。远程语音真实账户和中文准确率仍待验证。本机 WhisperKit 并未因此集成。

任务编辑页使用底部输入栏、发送/停止、真实流式自然语言和长期本机会话；返回自动保留草稿，管理模型切换到设置 Tab 并支持返回来源。流程、保留及原始录音外发例外见 [本轮对话约定](task-conversation.md)。

## 2026-11-23 阿里云任务模型

任务新建/编辑的文字对话、智能查找、今日概览及今日总结问答改用阿里云百炼。输入栏上方可直接选择模型和打开用量卡片；原有模型设置入口仍可操作。对话与总结独立绑定，查找跟随对话。新安装及首次升级默认 Qwen3.8-Flash；只迁移一次，此后保留分别选择的模型，不修改录音工具绑定或旧配置凭据。

候选按用户提供图片顺序展示，均使用 CSV 中 `openAiCompatible` 的业务空间地址及同一个内置 API Key：

| 显示名称 | API 模型 ID |
| --- | --- |
| Qwen4-Max | `qwen4-max` |
| Qwen3.8-Max | `qwen3.8-max` |
| Qwen3.8-Flash | `qwen3.8-flash` |
| Kimi（阿里直供） | `kimi-k3` |
| Qwen3.7-Plus | `qwen3.7-plus` |
| Qwen3.7-Max | `qwen3.7-max` |
| Qwen3.7-Flash | `qwen3.7-flash` |
| DeepSeek（阿里直供） | `deepseek-v4.1-flash` |

以上 ID 已使用所供 API Key 调用 `/models` 核对。文字请求使用流式回复和 `stream_options.include_usage`，Qwen 关闭额外思考以降低任务延迟；云端总超时 120 秒。内置配置只读，不显示密钥编辑页，凭据只能用于匹配的内置配置及地址。

每次 iPhone 构建运行 `scripts/prepare_aliyun_models.py`：优先读取 `ALIYUN_API_KEY` / `ALIYUN_BASE_URL`，否则使用 `ALIYUN_API_KEY_CSV` 指定文件或相邻 `../aliyunModel/aliyun-apikey.csv`、`~/aliyunModel/aliyun-apikey.csv`。当前实际来源为 `/Users/mulinzi/code/aliyunModel/aliyun-apikey.csv`。生成的 `AliyunCredentials.plist` 随 iPhone 安装包内置，手机无需另行导入；该私人文件被 Git 忽略，密钥不写入日志、配置 JSON 或 Watch 资源。没有源 CSV 时可复用已生成的本地文件；明确指定的文件缺失时会失败，避免误用旧凭据。

GitHub Actions 构建需要仓库 Secret `ALIYUN_API_KEY`，可选 `ALIYUN_BASE_URL` 用于指定同地域的业务空间地址。未提供地址时使用官方北京地域兼容入口。构建会检查最终 iPhone 包中确实存在凭据资源。

余量卡片明确显示“需在阿里云控制台查看”，详情打开北京地域免费额度页面，不虚构百分比或总额度。[官方鉴权文档](https://help.aliyun.com/zh/model-studio/cli/installation)说明 `usage free` 需要控制台登录，普通 API Key 不能直接查询账户免费余量。卡片另显示此设备从模型响应 `usage` 实际累计的输入、输出和总 Token；该值按业务空间及模型区分、跨启动保存，不代表账户余额，中断或未返回 usage 的请求可能漏计。免费额度及有效期以[控制台](https://bailian.console.aliyun.com/cn-beijing/costing-balance/free-quota)为准。

新增回归覆盖候选及稳定 ID、两个用途的一次性迁移与独立持久化、凭据目标校验、SSE 尾部 usage 包和缺失/异常计数、CSV 打包及错误输入不泄露密钥。

### 流式动效

所有内置候选请求 `stream=true`，已逐个用固定短文字实测，8 个模型均返回 HTTP 200、正文、结束标记及 usage。页面将真实 SSE 阶段映射为“准备回复 / 正在思考 / 正在整理 / 核对结果”；思考标记仅在服务返回 reasoning 包时出现，不展示内部推理、协议 JSON 或未经校验的属性。交互参考 [Claude 的处理状态及计时](https://support.claude.com/en/articles/8664678-change-the-model-effort-and-thinking-settings) 和 [Cursor 的流式生命周期](https://github.com/cursor/plugins/blob/main/cursor-sdk/skills/cursor-sdk/references/streaming.md)，视觉沿用现有两套主题。

等待和接收期间显示主题色环绕光点、计时与气泡流光；累积文字以独立的 24 ms 节奏推进，续包保留已显示前缀，按完整字符处理中文和组合 emoji，不把每个网络包当成一轮重播。回复结束后流光消退、状态变为完成；任务属性通过完整响应校验并合并到草稿后，实际修改的字段依次显示确认标签。停止和失败停止活动动效，不显示成功状态；历史消息不重播完成动画。

用户上滑阅读时保持当前位置；仅跟随最新回复时随实际渲染高度滚动。原生 Markdown 的选择与纯文本复制继续保留。减少动态效果时跳过渐进文字、光点旋转和标签位移，应用不活跃时暂停循环动效。

### 停止与对话记忆

任务对话和今日总结都提供“停止”，立即取消推理任务及底层网络连接，保留已收到的文字并标记“已停止”。不应用该轮未完成的任务属性，不显示完成动效；失效请求即使有迟到结果也不会覆盖界面。

同一任务的对话随草稿及任务单独保存在手机；已保存任务重新打开后可承接前文。今日总结按本地日历日保存独立会话、输入草稿和已收到的部分内容，关闭、切换页面或重启后恢复，当天模型切换不清空历史。跨日使用新一天的会话，前一天文件保留，不混入其他任务上下文。保存采用原子写入和 iOS 文件保护；读取失败保留旧文件，不用空会话覆盖。

模型每轮接收当前会话的完成消息，不再只发送最近 6 条。上下文最多 16,000 字符；超过后保留早期摘录及近期完整轮次，历史全文仍保存在本机。停止、失败及接收中的助手消息不作为完整回答送入记忆；前文仅承接称呼、偏好、约定和指代，不重新执行历史修改，最新任务草稿和本轮明确修正优先。
