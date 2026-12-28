# 工具目录与组织约定

Venus Tools 按业务模块组织任务、录音、AI 助手、视角和四隅。每个工具独立维护需求与业务代码，应用入口负责组装页面、导航和跨工具协调。

## 工具索引

| 工具 | 标识 | 需求文档 | 范围 |
| --- | --- | --- | --- |
| 任务提醒 | `task` | [任务模块需求](../../VenusTools/Tools/task/requirements.md) | 任务编辑、对话、执行记录、通知和手表同步；[首版历史需求](reminders.md)保留早期设计 |
| 录音分析 | `audio` | [录音需求](../../VenusTools/Tools/audio/requirements.md) | 手机与手表录音、转写、说话人、分析和同步 |
| AI 助手 | `assistant` | [对话与工具权限](../../VenusTools/Tools/assistant/requirements.md) | 离线常见问题、跨工具问答与操作 |
| 视角 | `perspective` | [视角接入与独立内容源协议](../../VenusTools/Tools/perspective/requirements.md) | 期刊、英语训练、书架、资源、反馈、原生 AI 助手和离线阅读 |
| 四隅 | `atlas` | [四隅需求与数据来源](../../VenusTools/Tools/atlas/requirements.md) | Apple 地图、收藏、AI 路线、天气、地理信息、任务关联和足迹 |

专注、换算、清单没有接入当前应用，相关原型代码已移除；[专注](focus.md)、[换算](converter.md)、[清单](checklist.md)和[旧版智能助手](ai-assistant.md)文档保留为历史参考。

应用级约束见 [应用需求](../../需求.md)，运行说明见 [仓库说明](../../README.md)，完整分层与依赖约定见 [代码结构](../development/code-structure.md)。用户后来明确的要求优先于早期原型描述；历史决策保留，避免丢失当时的设计依据。

## 工具内部结构

`VenusTools/Tools/task/` 和 `VenusTools/Tools/audio/` 共用以下结构：

```text
<tool-id>/
  requirements.md              正式需求入口
  Shared/
    Models/                    手机与手表共用的数据模型
    Rules/                     可独立测试的业务规则
    Storage/                   跨平台的文件存储与归档
  iOS/
    Views/                     页面
      Components/              本工具内部复用的界面组件
    Stores/                    页面状态与操作协调
    Services/                  平台能力与业务服务
  Watch/
    Views/                     手表页面
    Stores/                    手表状态、缓存与同步
```

录音专用的锁屏实时活动放在 `audio/iOS/Activity/`。仅为实际能力增加子目录，不为对称创建空壳。

## 公共能力与入口

- `VenusTools/Shared/Theme/`：主题和色彩。
- `VenusTools/Shared/Components/`：跨工具、跨平台基础界面组件。
- `VenusTools/Shared/Chat/Core/`：Markdown 文档、纯文本复制内容和流式文字缓冲。
- `VenusTools/Shared/Chat/Views/`：手机端聊天展示组件，通过平台条件与 Watch 隔离。
- `VenusTools/iOS/AI/`：模型配置、凭据、调用协议、本地推理和语音转写，供任务、录音和设置共用。
- `VenusTools/iOS/Media/`：音频样本读取、转换和音量计算。
- `VenusTools/iOS/Settings/Views/`：应用设置及模型管理界面。
- `VenusTools/iOS/App/`、`VenusTools/Watch/App/`：应用入口与工具组装。

## 开发约定

1. 工具目录名使用小写稳定标识；新增工具沿用同样的分层，并提供 `requirements.md`。
2. 页面与业务规则分开；工具专用逻辑留在工具内，多工具实际使用的能力提取到公共层。
3. 公共层不引用具体工具的状态或页面；设置页面也不从任务或录音模块取得通用模型管理组件。
4. 跨工具页面组装放在应用入口；Watch 的任务与录音切换由 `Watch/App/WatchContentView.swift` 负责。
5. 新增或移动文件时，同步 Xcode 分组、目标成员、Swift Package 测试路径与文档链接。
6. 目录重构保留已有数据文件名、UserDefaults/Keychain 键、模型标识、同步字段与 Codable 字段，避免已有数据失效。
7. 功能优化先更新正式需求，记录旧规则、新规则、日期、反馈或测试证据及迁移方式；历史需求不替代正式入口。
