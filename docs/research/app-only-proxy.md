# iOS 仅应用内代理可行性研究

- 研究日期：2026-10-19
- 状态：API 与工程结构研究；尚未实现、编译或连接实际代理服务器
- 目标：Venus Tools 的指定网络请求通过代理发出，不改变其他应用网络，不安装系统 VPN 配置，也不启动 iOS 系统 VPN。
- 与当前需求的关系：为 [设置需求](../setting.md) 的第三方模型访问和本机模型资源下载提供可选网络能力；本文件是方案建议，不修改已有需求基线。

## 1. 结论

可采用应用层代理实现上述效果。iOS 17 起，`URLSessionConfiguration.proxyConfigurations` 可为特定 `URLSession` 指定代理；Apple 的 `ProxyConfiguration` 支持 HTTP CONNECT、SOCKSv5 等配置。该方式控制网络会话，不创建系统 VPN 接口或修改全局路由，因此可以用于本应用自己的 HTTP/HTTPS 请求。

本仓库的 iPhone 最低版本为 iOS 17，符合该 API 的最低版本。版本依据已核对 Apple 文档 JSON 的 `metadata.platforms`；不是根据网页示例推测。

“仅本应用”应理解为本应用明确接入该网络层的请求。没有一个普通应用开关，可以自动接管整个进程中所有 SDK、系统服务和 Watch 的网络。请求发起方、下载器和内嵌网页必须逐项接入。

依据：[URLSession 代理配置](https://developer.apple.com/documentation/foundation/urlsessionconfiguration/proxyconfigurations)、[ProxyConfiguration](https://developer.apple.com/documentation/network/proxyconfiguration)。

## 2. 与系统 VPN 的区别

| 路径 | 能否满足本次目标 | 原因 |
| --- | --- | --- |
| 应用自己的 URLSession 使用 HTTP CONNECT / SOCKS5 | 可作为首选方案 | 作用域为该网络会话，无须启动系统 VPN |
| 系统 Personal VPN / Packet Tunnel | 不采用 | 属于系统 VPN 管理与路由机制，与“不启用系统 VPN”的目标不同 |
| iOS Per-App VPN / NEAppProxyProvider | 不作为普通个人应用方案 | 官方的正式 iOS Per-App VPN 配置依赖 MDM 管理及关联的受管理应用；不是普通 App 内设置即可启用的功能 |
| 应用进程中的节点协议客户端 | 可进一步评估 | 仅显式接入的连接使用其传输能力；必须采用不依赖 TUN/系统 VPN 的实现方式，并处理运行库、许可证与生命周期问题 |

不要因名称包含“App Proxy”便认为 `NEAppProxyProvider` 等于普通应用的私有网络代理。Apple 的 Per-App VPN 属于另一套系统管理能力。

依据：[NETunnelProviderManager 的 Per-App VPN 说明](https://developer.apple.com/documentation/networkextension/netunnelprovidermanager)、[VPN 流量路由](https://developer.apple.com/documentation/networkextension/routing-your-vpn-network-traffic)。

## 3. 当前应用的接入范围

```text
第三方文字模型 API ─┐
模型列表与配置测试 ├─ 公共网络层 ─ 指定代理服务器 ─ 实际服务
模型资源下载器 ───┘

本机 Qwen / 视觉模型 / WhisperKit 推理 ─ 本机处理
局域网模型服务 ─ 按单独网络策略连接局域网
```

| 请求或功能 | 方案建议与边界 |
| --- | --- |
| 第三方模型调用、流式文字响应 | 使用注入的公共网络客户端；目标地址与 API 凭据仍由模型配置管理 |
| 获取模型清单、测试配置 | 与正式调用使用相同路由，避免“测试直连成功、正式代理失败”的不一致 |
| MLX 文字与视觉权重下载 | 下载器统一接入代理；权重、配置、分词器、图像处理器等辅助资源均纳入清单；支持下载器注入或预下载后从本地目录加载 |
| WhisperKit 模型下载 | 可由公共下载器准备本地模型及分词器，再通过本地目录加载并关闭运行库自动模型下载；仍须检查分词器等辅助文件是否会触发额外访问 |
| 本机文字、图片与语音推理 | 完整资源就绪后不需要网络，不因开启代理而变为云端推理 |
| 局域网 Ollama / LM Studio | 默认不应用新增代理，按现有局域网配置连接；若需要通过代理访问，需显式选择并验证代理能到达该地址 |
| 将来增加 WKWebView | 通过相应 `WKWebsiteDataStore.proxyConfigurations` 单独配置；URLSession 的配置不会自动覆盖 WebKit |
| Apple Watch | 不自动继承 iPhone 的网络会话；现有任务同步仍使用 WatchConnectivity。如将来需要代理模型请求，优先由 iPhone 代为请求再返回结果 |
| 外部 Safari、其他 App、系统服务 | 本方案不配置这些组件的网络 |

MLX 已提供从本地目录加载的路径；WhisperKit 配置包含 `modelFolder`、`tokenizerFolder` 与 `download`。实施时固定运行库版本，按该版本实际接口适配，不能只修改一处 `URLSession.shared` 就宣称覆盖所有模型下载。

依据：[MLX 模型加载实现](https://github.com/ml-explore/mlx-swift-lm/blob/main/Libraries/MLXLMCommon/ModelFactory.swift)、[WhisperKit 配置](https://github.com/argmaxinc/argmax-oss-swift/blob/main/Sources/WhisperKit/Core/Configurations.swift)、[WhisperKit 加载实现](https://github.com/argmaxinc/argmax-oss-swift/blob/main/Sources/WhisperKit/Core/WhisperKit.swift)、[WebKit 代理配置](https://developer.apple.com/documentation/webkit/wkwebsitedatastore/proxyconfigurations-6g21z)。

## 4. 节点类型决定实施工作量

| 已有节点类型 | 能否直接用原生代理 API | 工作量判断 |
| --- | --- | --- |
| HTTP CONNECT 代理 | 可以作为候选 | 接入工作较少；服务器鉴权与目标协议仍需实测 |
| 通过 TLS 连接的 HTTP CONNECT 代理 | 可以作为候选 | 推荐的远程接入方向；配置 TLS 选项及正常的证书验证 |
| SOCKS5 代理 | 可以作为候选 | 需验证认证、目标域名解析及大文件下载；SOCKS5 协议本身不提供传输加密 |
| Shadowsocks / VMess / VLESS / Trojan 等节点或订阅 | 不能直接作为 Apple 的 HTTP CONNECT / SOCKS5 配置 | 另加对应协议客户端，或由服务商提供兼容的 HTTP/SOCKS 入口；订阅解析、协议版本、传输选项需专项研究 |
| WireGuard / IKEv2 / OpenVPN 配置 | 不能直接作为 URLSession 代理使用 | 常规系统 VPN 接法不符合本次目标，需重新评估是否有适合的应用层入口 |

代理开关不会自动提供出口服务器。需要用户提供手机能够访问的服务器地址、端口和必要凭据。iPhone 上的 `127.0.0.1` 指手机自身，不能代表用户电脑或远端代理。

应用内嵌节点核心时，可考虑让其仅监听本机端口，再使应用自己的 URLSession 连接这个端口；这是候选架构，不代表现有任一 VPN SDK 都能这样工作。普通应用进程被 iOS 挂起后，该核心也不能按持续运行的服务作保证。

## 5. 原生 API 示意

下面展示连接一个已存在、支持 TLS 的 HTTP CONNECT 代理。地址为占位示例，没有实际发起请求；这是研究用代码，尚未在本工程编译。

```swift
import Foundation
import Network

@available(iOS 17.0, *)
func makeAppProxySession() -> URLSession {
    let endpoint = NWEndpoint.hostPort(
        host: "proxy.example.com",
        port: 8443
    )
    var proxy = ProxyConfiguration(
        httpCONNECTProxy: endpoint,
        tlsOptions: NWProtocolTLS.Options()
    )
    proxy.allowFailover = false

    let configuration = URLSessionConfiguration.default
    configuration.proxyConfigurations = [proxy]
    return URLSession(configuration: configuration)
}
```

- SOCKS5 使用 `ProxyConfiguration(socksv5Proxy: endpoint)`；不是将 SOCKS URL 填进 API Base URL。
- 需要用户名密码时使用 `applyCredential(username:password:)`，凭据由 Keychain 获取。代理凭据与模型 API Key 分开管理。
- `tlsOptions` 为空时，连接 HTTP CONNECT 代理本身使用明文 HTTP；传入 TLS 选项要求服务器支持 TLS。连接代理的 TLS 与访问目标 HTTPS 的 TLS 是两层不同连接。
- Apple 明确 HTTP CONNECT 配置仅处理 TCP，不能据此承诺任意 UDP/QUIC 连接已代理。
- `allowFailover = false` 用于要求该代理失败时不回退到非代理连接；仅对经过此配置的受支持请求有效，不能覆盖绕过网络层的请求。
- `proxyConfigurations = []` 表示跟随系统默认代理设置，不等于强制绕过已有系统 VPN 或 Wi-Fi 代理。
- 网络会话创建后配置固定；更换代理时应创建新会话，并为旧请求设计取消、重试或完成策略。

依据：[CONNECT 与 TLS 选项](https://developer.apple.com/documentation/network/proxyconfiguration/init(httpconnectproxy:tlsoptions:))、[代理认证](https://developer.apple.com/documentation/network/proxyconfiguration/applycredential(username:password:))、[回退设置](https://developer.apple.com/documentation/network/proxyconfiguration/allowfailover)、[会话配置不可变行为](https://developer.apple.com/documentation/foundation/urlsession/configuration)。

## 6. 建议的设置与职责

建议在现有设置 Tab 新增“网络代理”，与“模型配置”分开管理；它是应用设置，不增加独立工具 Tab。首版可先支持一个活动代理，后续再增加多个命名代理与规则。

建议字段：启用状态、代理协议、服务器、端口、可选用户名密码、是否对代理使用 TLS、测试连接。初始关闭；只在用户主动启用时应用。

建议首版范围为第三方文字 API、配置测试及模型下载；局域网服务默认使用普通系统网络路径。UI 显示当前代理是否可用，启用后代理不可达应说明失败，不悄悄改走非代理路径。代理连接成功不等于目标模型调用成功，两种测试分开显示。

网络层建议分为 `ProxyConfigurationStore`、`NetworkClientFactory`、`ModelResourceDownloader` 与各远程模型适配器；SwiftUI 页面只读写设置和展示状态。该方案与现有 UI、模型推理、工具逻辑分层的要求一致。

## 7. 实施前必须验证的边界

1. **覆盖范围：** 清点所有请求来源。SDK 内部的共享会话、分词器下载、模型元信息和重定向 CDN 都可能有独立网络路径。
2. **认证兼容：** API 提供凭据设置，但不据此保证所有代理服务均能认证成功；Apple DTS 记录过自定义代理认证的兼容问题，需验证实际服务器与目标 iOS 版本。
3. **后台下载：** 系统后台 URLSession 可以在应用挂起时下载 HTTP/HTTPS 文件，但代理认证、暂停恢复、重定向和目标系统版本的组合仍待实测。若依赖应用进程中的本机代理核心，不能承诺应用挂起后下载继续。
4. **DNS 与协议：** 区分代理服务器域名解析和目标域名解析；不要未经抓包验证便宣称全部 DNS 都经代理。首版覆盖 HTTP/HTTPS 请求，不承诺所有 UDP、QUIC、系统服务流量。
5. **TLS 与凭据：** 保持 HTTPS 正常证书验证；不安装中间人根证书、不全局放宽 ATS，不在日志、普通配置或 Watch 同步数据中写入密码与 API Key。代理提供网络出口，不改变模型服务的账号、地域或服务资格要求。
6. **现有系统网络：** 本方案不主动切换系统 VPN；用户原本启用的系统 VPN、Wi-Fi 代理及企业网络策略仍可能影响连接到代理服务器的路径。

依据：[Apple DTS 关于代理认证的说明](https://developer.apple.com/forums/thread/774292)、[系统后台下载](https://developer.apple.com/documentation/foundation/downloading-files-in-the-background)。以上是实施验证项，不是已经发现本项目存在故障。

## 8. 后续验证计划

以下验证尚未执行；需要实际代理与配对的 iPhone 16。

| 验证 | 预期 |
| --- | --- |
| 系统 VPN 关闭，启用应用代理访问自有测试服务 | 服务记录代理出口，iOS VPN 配置与开关没有被应用改变 |
| 同时从 Safari 或其他 App 访问对照服务 | 本功能未改变其他应用的路由 |
| 代理故障，但目标可非代理访问 | 标为必须代理的请求失败，不回退直连 |
| 分别验证无认证、有效认证与错误认证 | 能区分成功与认证失败，日志无凭据 |
| 通过代理调用模型、获取清单、流式输出并取消 | 各链路一致使用所选代理，取消后不续发请求 |
| 下载包含 CDN 重定向及辅助文件的模型，暂停与恢复 | 文件清单全部覆盖，校验通过，不遗漏分词器与处理器 |
| 原生远程代理下锁屏及应用挂起后下载 | 记录实际后台行为；未通过前不宣称具备后台代理下载能力 |
| 更换代理、关闭代理、切换 Wi-Fi/蜂窝 | 在途请求策略可解释，新请求使用新配置，原有下载网络权限规则继续生效 |
| 模型完整缓存后断网运行本机推理 | 能离线处理，代理不成为本机推理前提 |

## 9. 推荐下一步

优先支持原生 HTTP CONNECT（可使用 TLS）与 SOCKS5，将应用自己管理的 API 和模型下载统一接入；首先用真实节点完成前台访问和代理失效测试，再验证后台大文件下载。如果目标是直接导入现有机场订阅，先明确订阅中的节点协议，再选择不依赖系统 VPN 的协议实现与发布方式。
