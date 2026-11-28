# 视角 UI 与 HTTPS 接口协议 v1

## 界面与交互

iPhone 底部页签顺序为「任务 / 录音 / 视角 / 设置」。「视角」沿用 Venus 的主题皮肤，首页显示日期和「全部 / 热点新闻 / 好文 / 诗歌」。默认进入「全部」，先显示服务器指定的精选封面卡，再按编辑顺序显示推荐列表。切换分类时，精选内容也可以出现在自己的分类列表中。

内容编排参考《每日英语听力》的每日更新和分类浏览方式。[App Store 产品页](https://apps.apple.com/cn/app/id570118289)

| 区域 | 展示和交互 |
| --- | --- |
| 页首 | 显示当前所阅期刊日期。右上角按钮和下拉手势都可刷新。 |
| 精选 | 大图、标题和简介。点击进入原生阅读页。 |
| 推荐列表 | 缩略图或分类图标、栏目、标题、作者或来源，以及有数据时的估算阅读时间。 |
| 阅读页 | 显示标题、作者、来源和封面。正文使用适合阅读的字号和行距，诗歌保留分行。提供原文地址时显示「查看原文」。 |
| 状态 | 首次加载显示进度。当天待发布、分类为空、加载失败和内容下架分别有相应提示。列表请求失败时保留同源的上一次缓存，并显示期刊日期和缓存提示。 |

## 地址与传输

| 项目 | 约定 |
| --- | --- |
| API 根地址 | 由部署环境提供，例如 `https://content.example.com`。接口路径拼接在根地址之后，根地址可包含部署前缀。 |
| 版本 | 路径使用 `/v1/perspective`。v1 客户端忽略新增字段。现有字段类型、含义或栏目枚举的破坏性变更使用新版本。 |
| 传输和格式 | API 使用 HTTPS 和系统信任的证书。响应直接由配置的服务器返回。客户端发送 `Accept: application/json`，带响应体的 JSON 使用 UTF-8 和 `Content-Type: application/json`。 |
| 鉴权 | v1 是公开只读接口，客户端匿名请求。 |
| 日期 | 日版以 `Asia/Shanghai` 的自然日为准，日期格式为 `yyyy-MM-dd`。时间戳使用带时区的 RFC 3339，允许秒的小数部分。 |

客户端通过 Xcode 的用户自定义构建设置 `VENUS_PERSPECTIVE_BASE_URL` 注入实际地址，也可以将其作为 `xcodebuild` 的参数传入。该值会写入应用的 `VenusPerspectiveBaseURL` 配置项。地址留空时，Debug 和 Release 构建都显示标有「内容预览」的本地样稿。配置有效的 HTTPS 地址后，客户端从该服务读取日版和详情。地址格式有误时，页面会提示检查配置。

## 获取当日列表

`GET /v1/perspective/feed`

服务器按收到请求时的北京时间返回当天的一期。所有栏目共用同一份列表，客户端本地筛选。当天暂未发布时返回同样结构的 `200`，其中 `editionDate` 为当天日期，`items` 为 `[]`，`featuredId` 为 `null` 或省略。响应体解压后最多 256 KiB。

```json
{
  "editionDate": "2026-11-27",
  "updatedAt": "2026-11-27T09:30:00+08:00",
  "featuredId": "river-city",
  "items": [
    {
      "id": "street-shade",
      "kind": "news",
      "title": "给街道降温，可以从哪里开始？",
      "summary": "从树荫、路面和公交站看城市的降温措施。",
      "source": "城市观察",
      "readingMinutes": 3
    },
    {
      "id": "river-city",
      "kind": "article",
      "title": "一条河，如何改变一座城？",
      "summary": "沿着一段河岸读懂城市的变化。",
      "source": "视角编辑部",
      "coverUrl": "https://cdn.example.com/perspective/river-city-01.jpg",
      "readingMinutes": 4
    },
    {
      "id": "poem-shanju-qiuming",
      "kind": "poem",
      "title": "山居秋暝",
      "summary": "明月松间照，清泉石上流。",
      "source": "唐诗",
      "author": "王维"
    }
  ]
}
```

| 字段 | 类型 | 规则 |
| --- | --- | --- |
| `editionDate` | string | 必填，当前日版日期。 |
| `updatedAt` | string | 必填，本版本日版的更新时间。有内容更新时随版本调整。 |
| `featuredId` | string 或 null | 选填。提供时必须引用 `items` 中的一个 `id`。 |
| `items` | array | 必填，0–50 条，按编辑希望展示的顺序排列。 |
| `items[].id` | string | 必填，全局稳定且在本列表内唯一，取 1–64 位 ASCII 字母、数字、下划线或连字符。文章修订、跨日再推荐均沿用同一 ID，撤稿后的 ID 保留。 |
| `items[].kind` | string | 必填，`news` 热点新闻、`article` 好文、`poem` 诗歌。 |
| `items[].title`、`summary`、`source` | string | 必填，非空纯文本。依次为标题、简介和署名来源。 |
| `items[].author` | string 或 null | 选填，作者署名。 |
| `items[].coverUrl` | string 或 null | 选填，图片的绝对 HTTPS URL。推荐横向 3:2 构图，列表会从中心裁成方图。图片更换时使用新 URL，方便刷新缓存。 |
| `items[].readingMinutes` | integer 或 null | 选填，正整数，估算阅读分钟数。 |

### 刷新与缓存

- 列表的 `200` 返回 `ETag`，例如 `"perspective-2026-11-27-3"`。当日期、排序、精选项或任一展示字段变化时更新 ETag。
- 客户端刷新时发送 `Cache-Control: no-cache`。已有 ETag 时在 `If-None-Match` 中原样发送。服务器按当前日版做校验，匹配则返回 `304`、当前 ETag 和空响应体，否则返回新列表。
- 共享缓存可使用 `Cache-Control: public, max-age=300`，日版离午夜不足五分钟时相应缩短有效期。
- 客户端在进入页签或回到前台时检查更新。同一日版最近一次成功校验距今不足五分钟时，可继续展示当前列表。手动刷新立即校验。最近一次成功获取的列表及 ETag 会保存到本机缓存，`304` 沿用该列表。

## 获取阅读详情

`GET /v1/perspective/items/{id}`

用户点开内容时请求此接口。只要内容仍处于发布状态，跨日也可以用相同 ID 读取。成功返回 `200`，响应体解压后最多 512 KiB。

```json
{
  "id": "poem-shanju-qiuming",
  "body": "空山新雨后，天气晚来秋。\n明月松间照，清泉石上流。\n竹喧归浣女，莲动下渔舟。\n随意春芳歇，王孙自可留。"
}
```

| 字段 | 类型 | 规则 |
| --- | --- | --- |
| `id` | string | 必填，与请求路径中的 ID 相同。 |
| `body` | string 或 null | 选填，UTF-8 纯文本。文章用两个换行分段，诗歌用单个换行分行。 |
| `sourceUrl` | string 或 null | 选填，原文的绝对 HTTPS URL。提供时显示「查看原文」入口。 |

成功响应至少提供非空 `body` 或有效的 `sourceUrl`。只提供原文链接时，阅读页仍显示列表中的简介和出处。离线时可浏览已缓存的列表和简介，打开详情时会检查网络。

## 错误响应

| HTTP 状态 | `error.code` | 使用场景 |
| --- | --- | --- |
| `400` | `INVALID_REQUEST` | 请求参数格式有误。 |
| `404` | `CONTENT_NOT_FOUND` | 指定 ID 暂无可读内容。 |
| `410` | `CONTENT_WITHDRAWN` | 指定内容已下架。 |
| `429` | `RATE_LIMITED` | 请求超过限额。响应可通过 `Retry-After` 指示重试时间。 |
| `503` | `SERVICE_UNAVAILABLE` | 服务暂时不可用。 |

```json
{
  "error": {
    "code": "CONTENT_WITHDRAWN",
    "message": "This item has been withdrawn."
  }
}
```

客户端依据 HTTP 状态显示本地提示。详情的 `404` 或 `410` 显示「本篇暂不可用」，网络错误和服务端异常提供重试。接口或封面地址应在 HTTPS 下稳定可访问。
