# Venus Remotes 与 iPhone 同步

## 登录与离线使用

首次打开直接显示原生登录表单，也可选择离线使用，之后点任一首页右上角头像，从「设置 → Venus Remotes」进入。登录、注册、绑定邮箱和重置密码沿用网关的 HTTPS 验证流程。勾选记住登录可将会话延长到 7 天，应用不保存密码。Venus 通过 `GET /oauth2/account` 验证身份，确认账号后才开始传输资料。Apple 登录仍独立可用。

一份本机资料库只绑定一个网关账号。会话凭据保存在设备钥匙串。退出或会话失效后，本机数据仍可用，下一次需要登录原账号。断网时退出只清除本机凭据，服务器会话按原有效期失效。首次同步包括已有数据和录音原件，可能消耗较多流量。

庶务和拾音始终先读写原有本机文件。登录、回到前台和恢复联网时会检查远端版本。保存任务、完成或删除任务、保存或删除录音、完成转写、保存分析和更改已支持的偏好会触发同步。连续保存会合并，传输期间的新操作会在本轮结束后补传。空闲时不轮询资料库。失败后最多自动重试四次，系统挂起后下次回前台继续。可点「立即同步」手动触发。离线不提供需要联网的模型推理、外部原文或新期刊。

| 模块 | 同步内容 |
| --- | --- |
| 庶务 | 任务、回收站状态、历史版本、执行记录、任务对话、今日对话和引用的图片 |
| 拾音 | 录音、补录音轨、标题、笔记、转写、说话人、最新分析缓存、会议成果和生成的 PDF 或 Word 文档 |
| 偏好 | 皮肤、任务清单与日历的时间线开关、任务排序、录音品质、地图的 3D 显示、城市建筑、天气和节日装饰 |
| 视角 | 使用 SwiftUI 展示网关数据。书架、收藏、反馈和助手沿用服务端账号，英语学习记录按账号保存在本机。最近打开的期刊正文另存为离线副本 |

偏好只同步已明确保存的白名单项，每项独立处理。普通资料的记录形式、传输和删除规则仍在 `config/nginx-manager/venus-sync.json` 的 `recordTypes`；记忆场景的范围、轮数和摘要规则在 `config/nginx-manager/ai_memory.json` 的 `scenes`。其中 `scenes.task.archive` 和 `scenes.daily.archive` 只描述归入记忆库的任务对话和每日对话，共用传输与删除规则在 `conversationSync`。对话及图片实际保存在 `venus-gpt-conversations.sqlite`。业务 JSON 仍由 Venus 编码和解码。安装迁移使用 `node remote/manager/install-conversation-memory.mjs /data/software/venus-remotes`。

临时编辑草稿、Watch 通信回执、转写队列、处理日志和设备凭据不参与资料同步。

## 安装包与续签

管理员可在「账户管理 → Venus 安装包」编译当前代码并发布，再选中版本，点对应账户的「发起安装」。iPhone 的「视角 → 账户管理」也提供安装包管理。用户在「设置 → 安装包与续签」查看待同意请求，或直接选择安装包自行安装。安装早于本机或最新发布版本的包时，客户端会再次确认具体版本。

安装主机在 Mac 上使用 Xcode 和已配对的 iPhone。首次连接时请信任 Mac，打开开发者模式。通过 Tailscale、局域网或 USB 连接，保持手机解锁。安装主机只向持有本次确认凭据的 iPhone 安装。请求在离线期间保留，用户可以稍后同意或取消。

安装后脚本会尝试打开 Venus。应用首次进入前台时，按手机、手表和扩展中最早的签名到期时间，在前一天本地时间 20:00 创建一次性「重新认证 Venus」任务，替换本机上一次的激活提醒。新版本提醒可在设置中关闭，每个版本最多提醒一次。

在 macOS 的 Venus 工作区运行以下命令。安装主机使用当前 Mac 用户的 Xcode 开发者账号和个人团队签名，需要访问工作区与 Remote 数据目录。首次使用时，可通过本机安装脚本把带确认功能的客户端装到已配对的手机上。

```sh
node remote/manager/install-packages.mjs /data/software/venus-remotes
python3 scripts/setup_install_worker.py /data/software/venus-remotes
bash /data/software/venus-remotes/macos/remote.sh restart manager
scripts/install_venus.command --personal-team
```

安装数据保存在 Remote 的 `data/nginx-manager/venus-install/`。登录用户可选择最近三个包。每条未完成的请求通过硬链接保留指定 IPA，直到安装完成或取消。请求记录保存在 `install.sqlite`。安装前会验证包的校验值、签名团队、设备和有效期。更新时可以直接使用剩余有效期超过一天的签名。同版本续签、签名过期或设备需要新描述文件时，Xcode 会重新签名指定包。

## 登录自动配置与直连

高德与百炼分别使用部署目录下的 `config/nginx-manager/alimap.json` 和 `config/nginx-manager/alicloud.json` 的 `apiKey`。登录或恢复会话时，手机分别通过 `POST /oauth2/account/atlas-key` 和 `POST /oauth2/account/aliyun-key` 领取加密配置。百炼设备密钥供转写和云朗读等设备直连功能使用；国内文字模型由 Manager 按登录账号代调，不从手机直连。登录期间同步时检查配置，距上次成功满六小时才重新领取，失败后三分钟内不重复请求，旧值仍可用。两项均存入设备钥匙串，退出账号不会清除，禁用账号后要在服务商处轮换密钥才能撤回使用权。所有领取同一把密钥的设备共享服务商额度。

四隅路线和路况直连高德，离线街道包仍由 Venus 托管。Remote 下发的百炼文字模型通过 `POST /oauth2/venus-domestic/v1/chat/completions` 或 `/responses` 由 Manager 代调，模型列表、账号、速率和并发都在 Manager 校验；问答仍使用 `ai_memory.json` 的场景记忆接口。转写保持 iOS 直连百炼，不写场景记忆。个人保存的百炼密钥仍用于转写。视角的百炼云朗读由 iOS 直接调用，密钥保留在本机。精听讲解由 Manager 按 `listen` 用途调用 Codex，失败时直接返回错误。阅读助手使用 Remote 登录和 Manager 托管的 GPT 会话。独立浏览器继续使用原有服务端流程。退出后可继续使用本机服务，视角在线账号和托管模型仍需登录。

首页 AI 助手按需搜索。两种请求的 JSON 都仅含 `model` 和 `query`。网关校验 HTTPS、同源 Origin 和登录会话，共用每账号每分钟 12 次的搜索限额。Manager 按 `venusWebSearch` 配置启动独立的 Codex 原生实时搜索，限时 65 秒，最多返回 6 个去重来源。

- 百炼和腾讯云模型通过 `POST /oauth2/venus-search/v1` 查询，当前模型也必须在 `venusDomesticChat` 允许列表中。
- 托管 GPT 通过 `POST /oauth2/venus-gpt/v1/web-search` 查询，须匹配 `venusGPTChat` 的 Codex 配置和允许列表。搜索会话只接收本轮已校验的关键词，来源取自 Codex 原生搜索结果。没有成功检索和有效来源时不生成实时答复。
- iPhone 使用 `Accept: text/event-stream` 接收搜索进度和结果。Nginx 在这两个路径单独转发 `Accept`，关闭响应缓冲并将读取超时设为 75 秒。普通 JSON 请求仍返回 JSON。

macOS 增量安装使用 `node remote/manager/install-search.mjs /data/software/venus-remotes`，再从部署目录执行 `bash macos/remote.sh restart manager`。用部署目录下的 `macos/runtime/nginx/nginx -t -p "$PWD/" -c config/nginx/nginx-macos.conf -e log/nginx/error.log` 检查配置，再以相同参数将 `-t` 换成 `-s reload` 重载 Nginx。可在仓库运行 `node --test remote/manager/venus-search.test.mjs` 验证。

国内文字模型代调的增量安装使用 `node remote/manager/install-domestic.mjs /data/software/venus-remotes`。安装器更新 Manager 模块、认证路由、Nginx 限额和部署目录的 `ai_model.json` 访问策略，不改转写的 `device` 路径。安装后重启 Manager、重载 Nginx。旧版 iPhone 仍会带原有百炼密钥直连；更新后的客户端才会使用 Manager 代调。

在已安装模型配置接口的 Manager 上执行 `node remote/manager/install.mjs D:/software/venus-remotes --direct-only`，再重启 NginxManager。后续更换 JSON 的密钥无需重启。配置文件仅存放于部署目录，不进入仓库和应用包。

## 自动配置模型

登录后自动获取 Manager 配置的 GPT-6、国内对话和语音转文字模型，每六小时刷新。对话选模列表在模型名后显示供应商，GPT 排在前面并默认选中。设置首页只保留“添加新模型”。

腾讯云 TokenHub 的 API Key 保存在 Manager 的 `config/nginx-manager/tencentcloud.json`。Manager 根据 `sources.tencent.chatModels` 和 `purposes.venusDomesticChat.tencentModels` 开放模型，通过 `model-keys` 的 `domesticModels` 下发国内模型列表，`tencentModels` 标识其中的腾讯云型号。腾讯云密钥只用于服务端代调。

- 阿里云百炼使用 `config/nginx-manager/alicloud.json` 中的 `apiKey`。所有已登录账号都可通过 `POST /oauth2/account/model-keys` 领取 Manager 允许的文字及转写模型列表和设备直连用密钥。Manager 校验登录会话、来源、账号和 CSRF 令牌，使用设备本次请求生成的公钥加密下发配置。Venus 将设备密钥写入钥匙串，直连百炼转写及云朗读；文字请求由 Manager 使用服务端密钥转发。停用账号无法撤回已下发的设备密钥，需要撤销时请在百炼轮换。
- GPT 由 Mac 上的 Manager 通过 Codex 代调，使用 `ai_model.json` 的 `venusGPTChat` 用途和 `sources.codex` 模型源。手机请求模型配置时发送 `catalog=2`，获取已开放的 GPT-6 型号，所有 Astra 型号均不开放。默认使用 GPT-6.2 Sol。普通对话经 `/oauth2/venus-gpt/v1/chat/completions` 或 `/oauth2/venus-gpt/v1/responses` 发送，最多 16 MiB。阅读助手使用 `appLoad`、`appAsk`、`appClear`。Manager 按 `ai_memory.json` 将记忆分账号、分场景保存在本地 SQLite。首页 AI 助手按对话隔离，可只读检索本人其他场景的记忆。阅读助手按页面隔离，北京时间周一零点开始新会话。Codex 每次使用临时线程。普通对话没有 Mac 文件、命令、MCP 或内置联网搜索权限。首页公开检索使用上文的独立接口。退出登录后需重新登录才能使用代调。
- 场景记忆写入使用通用消息列表。Venus 给每轮提供稳定的 `turn` ID，每条消息包含 `role`、`text`、毫秒时间 `at` 和轮内 `index`。首页助手的回答可附带 `model`、`provider` 和 `modelTimeMs`，历史记录据此显示原始模型和累积用时。旧版的问答写入和已存记忆仍可读取。长期偏好与场景摘要继续从用户消息和助手最终消息提取。
- 选择支持加速的 GPT 后，点击闪电按钮切换标准和加速，推理程度可独立选择。加速默认关闭，开启后可能使用更多额度。普通对话保存当前选择，切换型号后恢复标准速度。阅读助手可在对话设置中切换速度。

## 一致性与恢复

拾音按 `analysis/{录音 UUID}` 同步每条录音的最新分析缓存。新报告成功保存后覆盖上一份缓存，追问保留在当前报告中。清空对话同步空消息列表，删除录音同步删除标记。首次同步或两端同时更新分析时，按缓存保存时间选取最新结果。旧版归档有独立 UUID，客户端在确认同一录音的新记录已同步后才清理旧记录。

常规同步依据本机内容摘要和服务器版本。每条记录独立提交，音频、图片和文档按 512 KiB 分块。服务端按账号去重，客户端只补传缺失的块。对话记录使用 `/oauth2/venus-gpt/conversation-sync`，其余资料使用 `/oauth2/venus-sync/v1`。安装迁移会把旧同步库中的对话正文及图片搬入记忆库。下载时校验块摘要，文件完整后才写入资料库。下载过程中若发现本机内容已变更，会推迟该条记录至下一轮。

离线期间的变更按最终保存结果同步。新建后删除且从未上传的记录不产生远程数据。已同步记录在本机永久删除后，重连时提交删除标记。首次上传前会保存临时检查点，防止上传成功但回执丢失后，离线删除的记录再次出现。

普通记录在两端都被修改时，先备份服务器版本，再按版本号提交本机修改或删除。如果服务器又有新版本，留到下一轮重新核对。用户明确删除的记录优先向当前服务器版本提交删除标记，不会因本机缺少旧检查点而重新下载。首次同步遇到同名普通记录时保留本机副本并采用服务器版本。可在「设置 → Venus Remotes → 冲突副本」导出未采用的版本和附件。回收站操作按普通编辑处理。服务器用空清单保留删除版本；任务对话和每日对话删除时清除对应的 AI 记忆和不再共享的当前内容块，其他未引用旧块七天后分批清理。

每日对话按日期保存在 Venus 本机，消息携带时间。今日任务概览的「历史」可查看各天对话及每条消息的时间；删除后本机立即移除，离线时保留删除队列，重连后向 Manager 提交空清单。JSON 正文由 Venus 客户端编码和解码，Manager 负责账号隔离、版本比较、摘要分块与删除标记，不重复维护业务字段规则。

## 部署与验证

Windows 部署目录为 `D:\software\venus-remotes`。现有 Nginx Manager 在 `app/nginx/manager`，认证入口在 `app/nginx/auth/gateway.mjs`。请求使用现有网关会话、同源 Origin 和 JSON。Manager 校验账号后才读写本机数据库：对话与记忆使用 `data/nginx-manager/venus-gpt-conversations.sqlite`，其余同步记录使用 `data/nginx-manager/venus-sync.sqlite`。备份时同时保留账号库和这两个数据库，采用 SQLite 一致性备份或停服复制数据库及其 WAL 文件。

从 Venus 仓库根目录执行以下命令可验证模块，或将它安装到兼容的 Venus Remotes 目录。安装器会检查插入位置，复制同步配置，重复运行不会重复插入。它不重启服务。`--direct-only` 模式只安装直连配置相关模块，不更新同步配置。

```powershell
node --test remote/manager/*.test.mjs
node remote/manager/install.mjs D:\software\venus-remotes
```

安装后检查 Nginx 配置并重启 NginxManager、重载 Nginx。Windows 可用部署目录的 `VenusRemotesCmd.ps1 Restart NginxManager` 和 `VenusRemotesCmd.ps1 Restart Nginx`。已有 macOS 迁移压缩包不会随 Windows 部署自动更新。若使用旧包，可将 `remote/manager` 复制到 Mac 后运行 `node install.mjs /path/to/venus-remotes`。

## 客户端回归检查

1. 在 Mac 上运行 `swift test --filter SyncPlanTests` 并构建 VenusTools iOS 目标。
2. 飞行模式下首次启动，跳过登录，新建任务、录音、补录和笔记，重新启动确认可读。
3. 联网登录并确认账号。用另一台设备登录同一账号，确认能打开同步的任务、原音和文档。
4. 两端离线分别编辑同一任务，再依次联网，确认版本收敛且冲突副本可导出。测试永久删除后旧设备重新联网不会复活记录。
5. 在传输大录音期间切换网络，确认恢复后能完整播放。打开视角正文，再离线阅读缓存。退出登录后检查同步停止。
6. 使用普通账号登录，检查 GPT 显示 Manager 调用，国内模型和转写密钥自动配置，统一选模列表以 GPT 开头。退出后验证 GPT 代调需要登录。

## MCP 扫码授权

登录后，从「设置 → Venus Remotes → 扫一扫」或「账户设置 → 扫一扫」扫描 Agent 展示的授权二维码。同一台 iPhone 可点链接中的「在此 iPhone 上打开 Venus」，也可以从扫码页面粘贴链接。确认客户端名称与 6 位核对码，选择授权或拒绝。仅接受 Venus 固定域名的配对地址和专用的 App 链接，扫码不会打开其他网址。

「MCP 已授权客户端」展示授权时间、到期时间和撤销入口。授权有效期 90 天。可查询本账号所有已同步的非回收站任务、添加任务，并通过“允许修改任务”单独开启修改权限。已有授权和新授权均可访问拾音。手动生成的网页 Token 单独列出。改密或停用账号会撤销全部授权。

拾音工具 `list_recordings` 分页列出所有已同步录音，`get_recording` 读取主录音、补录、笔记、转写、分析问答、会议成果和生成文档。文字和分析材料只读。Mac 上的 Manager 通过 `add_recording` 仅接收 WAV 或 M4A 音频原件，按现有导入音频的格式生成同步记录。客户端重新连接 MCP 后可刷新工具列表，手机可用「立即同步」获取新增录音。

Agent 在创建 mcp.json 的设备上按 Manager 的初始化说明启动 venus-pair.mjs。助手仅提交随机密钥的摘要，授权链接有效期 5 分钟。手机通过现有网关会话和 CSRF 校验批准请求，授权后助手把 Bearer 请求头写入 venus-remote 配置项。手机不接收客户端密钥。助手与授权接口由 Venus Remotes 的 Manager 提供，更新部署请保留该版本的任务同步扩展和扫码授权模块。
