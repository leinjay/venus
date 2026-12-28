# Perspective 原生接入与朗读

iOS 的「视角」使用 SwiftUI 和 Venus Remotes 的数据接口。浏览器仍使用原有网页。

## 在 macOS 发布英语课程

首次部署或更新 Remotes 覆盖发布器、网关配置后，在已运行的 Mac 服务上执行以下命令。需要 Python 3 和部署包内的 Node.js 与 Nginx。

```sh
python3 remote/perspective/install-lessons.py /data/software/venus-remotes --local-gateway
python3 remote/perspective/install-daily-listening.py /data/software/venus-remotes
```

脚本从已发布的课程初始化 `dist/lessons.json`，并更新 `src/publish-english.ts`。每天发布时，浏览器和原生客户端共用同一批筛选后的课程。脚本校验发布器和 Nginx 配置，配置有变动时热重载网关。重复执行不会重复插入规则。

在外接盘上部署时，`--local-gateway` 会将课表同时发布到当前用户启动盘的 `~/Library/Application Support/VenusRemotes/lessons.json`。请使用运行服务的账号安装。每份课表先写入同目录的临时文件，再原子替换。网关直接读取启动盘副本，重复安装时会保留此设置。

访问 `GET /venus_perspective/data/lessons` 需通过 Venus 账号验证。未登录时应返回 401，登录后应返回课程数组。课程音频、视频和逐词时间轴继续使用各自的接口。

### 每日英语听力

从北京时间 2026-12-27 开始，每天固定 A2 两篇、B1 两篇。保留客户端使用的课程标识，`support` 和 `extra-0` 对应 A2，`standard` 和 `stretch` 对应 B1。不再追加独立访谈。30 天的练习计划循环使用，课程按日期归档，历史课程保持原样。

第二条安装命令需要 Git。它更新 Dagu 选课、录音准备和网站发布脚本，可重复执行。每天 07:00 的原有任务会优先选择未发布过的 ELLLO 课程。每篇须有至少 50 个英文词的原文和可下载、可解码的原声 MP3。来源不可用或新课不足时，优先复用最久没听过的同级缓存课程。若仍凑不齐四篇，任务会报错并保留上次发布结果。

安装后可在 Venus 仓库根目录运行测试。需要立即更新当天课程时，再按调度顺序执行后三条命令。

```sh
root=/data/software/venus-remotes
PYTHONPATH="$root/code/dagu_task" "$root/app/dagu/.venv/bin/python" -B remote/perspective/test_daily_listening.py
"$root/app/dagu/.venv/bin/python" "$root/code/dagu_task/english_daily.py" &&
"$root/app/dagu/.venv/bin/python" "$root/code/dagu_task/english_media.py" &&
"$root/macos/runtime/node/bin/node" "$root/app/venus_perspective/src/publish-english.ts"
```

## 安装到已有的 Venus Remotes

在 Venus 仓库根目录使用部署环境的 Node.js 24 和 Git。部署树需要已安装 TypeScript 依赖。安装器会检查现有源码，应用 `reader.patch`，同步百炼服务、目录和测试文件，重新构建网页。可重复执行。若部署树有手动维护的音色，请先合并回这里的 JSON。

```powershell
$root = 'D:\software\venus-remotes'
node remote/perspective/install.mjs $root
Push-Location $root
node node_modules/typescript/bin/tsc -p tsconfig.json
node --test app/venus_perspective/test/*.test.mjs
.\VenusRemotesCmd.ps1 Restart Perspective
Pop-Location
```

保留网关现有的 `config/nginx-manager/alicloud.json` 和其中的 `apiKey`。未配置时仍可使用本地声音。只有登录用户能通过网关使用云端朗读。浏览器从 `books/voices` 获取可选音色，文章、练习和词典使用 `books/narrate`，书架仍按章节与段落请求 `books/speech`。服务只接受目录中已知的 ID，使用固定的北京百炼接口。MP3 通过 SSE 获取并拼接后再回传。文章与练习不写入书架音频缓存。试听使用固定样句。切换声音会清空旧缓冲，已经提交的合成请求可能产生费用。

## 更新音色

`aliyun-voices.json` 是与服务一起发布的目录快照。各行依次为模型档位、百炼音色 ID、显示名、性别、可用阅读语言和音色说明。每个档位的 ID 独立，名称可以重复。页面按语言过滤，本地声音取自原有模型目录。

使用 `python remote/perspective/refresh-voices.py` 从[百炼官方音色表](https://help.aliyun.com/zh/model-studio/qwen-audio-tts-voice-list)更新 Flash 和 Plus 的系统音色。仅收录适用于中、英、日文朗读的栏目。检查变更后重新运行安装与重启步骤。日常打开阅读页不依赖阿里云文档站。刷新脚本可接收下载的官方 HTML 文件路径，检测到目录缩小时会保留旧文件并报错。

## 验证

- 期刊打开中文文章，用当前声音按钮筛选 Flash 并搜索「安明远」，试听后选用。朗读时切换 Plus，再次打开文章应恢复选择。英文原文与日文译文的声音分开保存。
- 书架选段播放，试听其他声音后取消，确认听书记录不变。切换后检查进度、语速及下一章。模型和音色都计入音频缓存键。
- 在英语训练的 Voice demo、Read aloud 或词典喇叭旁切换声音，检查原声回放仍使用课程音频。练习和查词的云端选择仅在当前练习或网页会话生效。

## iOS 直连

上述云朗读的服务器合成路径适用于独立浏览器。App 从书库读取章节和目录，选用百炼声音时由手机直接合成，密钥不进入网页。助手的百炼备选由手机直接请求，生成后保存到原会话。需要配套安装 [Manager 直连支持](../../docs/development/venus-remote.md)。使用 `node --test Tests/PerspectiveWeb/*.test.mjs` 检查网页桥接，设置环境变量 `VENUS_REMOTES_TEST_ROOT` 指向安装根目录可同时检查部署版本，测试使用临时数据库和模拟服务。
