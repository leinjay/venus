# 代码结构与重构边界

当前录音流程及打包方式见 [audiov2 录音需求](../../VenusTools/Tools/audiov2/requirements.md)。

各页面的对话流程和工具范围见 [Venus 助手](../../VenusTools/Tools/assistant/requirements.md)。

## 目录职责

```text
VenusTools/
  Tools/
    assistant/                 助手、对话规划、工具权限和分析摘要
    task/                      任务业务
    audio/                     录音共享数据、Watch、录音活动与旧版源码
    audiov2/                   iPhone 录音界面、云端转写与会议流程
  Shared/
    Theme/                     主题、色彩与皮肤
    Components/                卡片、标题和标签
    Chat/
      Core/                    不依赖界面的文本处理
      Views/                   对话输入、操作记录和回复正文、操作确认、智能查找
  iOS/
    App/                       应用启动、导航和工具组装
    AI/
      Models/                  模型配置与协议数据
      Transport/               请求、响应和流式协议解析
      Stores/                  配置与凭据
      Services/                在线调用、本地推理和后台下载
    Media/                     通用音频读取与音量计算
    Settings/Views/            设置与模型管理
    Resources/                 手机图标、图片与转写测试样本
  Watch/
    App/                       手表启动与任务、录音页面组装
    Resources/                 手表图标
```

两个业务模块都采用 `Shared/{Models,Rules,Storage}`、`iOS/{Views,Stores,Services}`、`Watch/{Views,Stores}`。页面组件放在各自 `Views/Components`；录音的实时活动是额外的 iOS 扩展，位于 `audio/iOS/Activity`。具体文件见 [工具组织约定](../tools/README.md)。

## 复用与依赖

页面读取 Store 的状态并发起操作；Store 协调工具规则和服务。Shared 中的模型、规则和存储可以脱离手机界面运行，继续使用 Swift Package 验证。现有 Xcode 构建目标保留，目录分层不额外引入框架或包依赖。

语音资源管理、后台下载、离线识别原先集中在录音的 `WhisperKitTranscriptionService.swift`；现在分别归入 `iOS/AI/Stores/OfflineSpeechModels.swift`、`iOS/AI/Services/BackgroundModelTransfers.swift` 和 `iOS/AI/Services/OfflineSpeechTranscription.swift`，实际实现和支持的模型不变。语音结果结构在 `AI/Models/SpeechTranscript.swift`，公共转写不再依赖录音模块的类型。

音频转换在 `iOS/Media/AudioSamples.swift`，由转写和说话人服务共同使用。任务语音与录音共用 `AudioLevel`，沿用原来的采样步长和音量归一化公式。

模型管理中的 `QwenModelPanel` 归入设置目录；手表任务和录音的页面组装归入 `Watch/App`。这样设置不再依赖任务界面，任务的手表界面也不再负责组装录音页面。

聊天公共代码分成无界面的 Core 和 Views；主题文件只保留配色，基础卡片、标题和标签分别存放。录音列表、详情、分析历史、转写模型选择和滑动操作分别存放；任务卡片、依赖图、回收站、今日概览状态和媒体服务也从原来的聚合文件中拆出。

## 兼容边界

这次重构只调整目录、文件职责和内部类型命名，保留当前功能、界面文案、通知规则、模型调用参数与处理顺序。`ReminderStore`、`WatchReminderStore`、`RemindersView` 分别改名为 `TaskStore`、`WatchTaskStore`、`TaskListView`。

已有数据目录、JSON 文件名、Codable 字段、UserDefaults/Keychain 键、模型标识和 WatchConnectivity 协议字段保持原值。`VenusTaskCore`、`VenusRecordingCore` 等测试模块名保留，测试目录分别对齐为 `Tests/task` 和 `Tests/audio`。

只删除当前没有入口与调用方的专注、换算和简单清单实现，以及不可达的 `RecordingModelsView`。原型需求和历史文档保留；兼容旧录音数据所需的枚举值与解码逻辑继续保留。移除没有源码调用的 WhisperKit 包链接，保留已有的 Whisper 兼容字段与禁用模板。

## 验证方式

- `swift test`：任务、录音、聊天文本和模型协议的现有测试。
- `python3 -m unittest discover -s Tests/Packaging -v`：模型配置打包与手机安装包处理。
- Xcode 构建 `VenusTools`：检查手机、Watch 配套应用与实时活动扩展的文件引用和编译。
- 真机继续验证麦克风、长录音、通知、后台处理与手表同步；编译和规则测试不替代这些设备场景。

## 本次验证记录（2026-11-23）

重构在 `/Users/mulinzi/code/venus_tmp` 副本中完成，未将改动写回原工程目录。

- 101 项 Swift 测试全部通过：任务 53、录音 13、模型 26、聊天文本 9。
- 7 项打包测试全部通过。
- iPhone、Apple Watch 和录音实时活动扩展的 Debug 设备构建通过，关闭签名；没有安装到设备。
- 73 个 Swift 源文件的工程引用与目标成员检查通过，无重复编译项、无缺失引用；维护文档中的本地链接有效。
- 核对拆分前后 189 个类型与扩展的代码内容，除预期的内部重命名、提取和无调用代码删除外没有变更；现有测试源码完整保留。
- 移除 WhisperKit 及随之不再需要的依赖记录后，其余依赖的固定版本与提交保持不变。

尚未进行真机录音、通知与手表同步的交互回归。

## 迁回主目录

按用户要求，先将原 Venus 工作区提交为 `9bf8334`（Save task, audio and model updates before restructuring），再把重构副本迁入 `/Users/mulinzi/code/Venus`。迁移前的完整目录保留在 `/Users/mulinzi/code/Venus_before_refactor`；原 Git 历史与提交保留，重构改动尚未提交。
