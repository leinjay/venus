# Venus Remotes 与 iPhone 同步

## 登录与离线使用

首次打开可选择「前往登录」或「暂不登录，离线使用」。也可从「设置 → Venus Remotes」进入。登录使用网关原有的 HTTPS 页面和邮箱验证流程。Venus 通过 `GET /oauth2/account` 验证身份，确认账号后才开始传输资料。Apple 登录仍独立可用。

一份本机资料库只绑定一个网关账号。会话凭据保存在设备钥匙串。退出或会话失效后，本机数据仍可用，下一次需要登录原账号。断网时退出只清除本机凭据，服务器会话按原有效期失效。首次同步包括已有数据和录音原件，可能消耗较多流量。

庶务和拾音始终先读写原有本机文件。应用在前台启动、恢复网络、修改保存后以及每 45 秒检查变化。系统挂起后，下次回前台会继续。可点「立即同步」手动触发。离线不提供需要联网的模型推理、外部原文或新期刊。

| 模块 | 同步内容 |
| --- | --- |
| 庶务 | 任务、回收站状态、历史版本、执行记录、任务对话、今日对话和引用的图片 |
| 拾音 | 录音、补录音轨、标题、笔记、转写、说话人、分析归档、会议成果和生成的 PDF 或 Word 文档 |
| 视角 | 使用网关提供的完整网页。书架、收藏、反馈和助手沿用服务端账号，英语学习记录存放在本机的账号专属网页存储中。最近打开的期刊正文另存为离线副本 |

临时编辑草稿、Watch 通信回执、转写队列、处理日志和设备凭据不参与资料同步。

## 登录自动配置与直连

高德与百炼分别使用部署目录下的 `config/nginx-manager/alimap.json` 和 `config/nginx-manager/alicloud.json` 的 `apiKey`。登录或恢复会话时，手机分别通过 `POST /oauth2/account/atlas-key` 和 `POST /oauth2/account/aliyun-key` 领取加密配置。每个接口只返回对应的密钥。登录期间前台每六小时更新一次，失败三分钟后重试，旧值仍可用。两项均存入设备钥匙串，退出账号不会清除，禁用账号后要在服务商处轮换密钥才能撤回使用权。所有领取同一把密钥的设备共享服务商额度。

四隅路线和路况直连高德，离线街道包仍由 Venus 托管。百炼请求由手机发送，个人百炼密钥优先。视角网页的云朗读、助手和精听的百炼备用模型通过 iOS 原生代码直连，网页无法读取密钥。助手仍使用 Remote 登录、首选 GPT 和会话存储，百炼回答完成后将显示内容同步到对应会话。独立浏览器继续使用原有服务端流程。退出后可继续使用本机服务，视角在线账号和托管 GPT 仍需登录。

在已安装模型配置接口的 Manager 上执行 `node remote/manager/install.mjs D:/software/venus-remotes --direct-only`，再重启 NginxManager。后续更换 JSON 的密钥无需重启。配置文件仅存放于部署目录，不进入仓库和应用包。

## 一键配置模型

登录后打开「设置 → 一键配置 GPT 和阿里云」。已有本机密钥时先确认更新。按钮不会更改默认模型选择。更新服务器配置后可再次点击，刷新手机上的阿里云密钥和 GPT 模型列表。

- 阿里云百炼使用 `config/nginx-manager/alicloud.json` 中的 `apiKey`。所有已登录账号都可通过 `POST /oauth2/account/model-keys` 领取。Manager 校验登录会话、来源、账号和 CSRF 令牌，使用设备本次请求生成的公钥加密下发配置。Venus 将阿里云密钥写入设备钥匙串，直连百炼完成对话、搜索和转写。退出后仍保留该密钥，可在「设置 → 阿里云」移除。停用账号无法撤回已下发的密钥，需要撤销时请在百炼轮换。
- GPT 使用 `config/nginx-manager/openai.json` 中的模型配置和服务端密钥。设备只接收可用模型名称。对话、测试和搜索经 `/oauth2/venus-gpt/v1/chat/completions` 或 `/oauth2/venus-gpt/v1/responses` 交给 Manager。请求体最大 16 MiB。Manager 按账号统计调用，只接受配置列表内的模型。退出登录后需重新登录才能使用代调。既有个人 GPT 密钥和代理订阅保留，可在「设置 → GPT」切换回个人配置。

## 一致性与恢复

同步依据本机内容摘要和服务器版本，不依赖手机时钟。每条记录独立提交，音频、图片和文档按 512 KiB 分块。服务端按账号去重，客户端只补传缺失的块。下载时校验块摘要，文件完整后才写入资料库。下载过程中若发现本机内容已变更，会推迟该条记录至下一轮。

两端修改同一记录时优先采用已提交的服务器版本。本机尚未同步的不同内容和附件可在「设置 → Venus Remotes → 本机冲突副本」导出。已同步记录被永久删除时以删除为准。回收站操作按普通编辑处理。服务器用空清单保留删除版本，未引用的旧块在七天后分批清理。

## 部署与验证

Windows 部署目录为 `D:\software\venus-remotes`。现有 Nginx Manager 在 `app/nginx/manager`，认证入口在 `app/nginx/auth/gateway.mjs`。同步路由为 `POST /oauth2/venus-sync/v1`。请求使用现有网关会话、同源 Origin 和 JSON。Manager 校验账号后才读写本机 `data/nginx-manager/venus-sync.sqlite`，首次有效请求时建库。迁移或备份时保留同一份账号库和同步库，采用 SQLite 一致性备份或在服务停止时复制数据库及其 WAL 文件。

从 Venus 仓库根目录执行以下命令可验证模块，或将它安装到兼容的 Venus Remotes 目录。安装器会检查插入位置，重复运行不会重复插入。它不重启服务。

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
6. 使用普通账号登录并一键配置，检查 GPT 显示 Manager 调用，阿里云显示密钥已保存。退出后验证 GPT 代调需要登录，阿里云本机配置仍在。
