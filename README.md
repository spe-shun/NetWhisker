# DNS Viewer

DNS Viewer 是一个使用 Swift 和 SwiftUI 原生开发的 macOS 菜单栏应用。用户通过手动查询查看当前 DNS 配置、域名解析出的 IP、每个 IP 对应的系统路由接口及 IP 归属地，并可将选定网络服务的 DNS 设为 `127.0.0.1` 或恢复自动获取。

当前仓库已初始化，应用尚待开发。后续实现完成后，应将本段更新为实际状态，并补齐可直接使用的构建、运行和打包说明。

## 产品范围

应用常驻菜单栏，点击图标展开面板。面板顶部展示网络服务和当前 DNS，提供“设为 127.0.0.1”“恢复自动”和“全部查询”。网站列表中的每一行提供单独查询按钮，结果展示域名、DNS 配置入口、IPv4／IPv6、每个 IP 的路由接口和归属地。多个 IP 可以展开查看。

用户明确要求界面简单、原生，采用 macOS 的 Liquid Glass 设计和组件。不得添加副标题、常驻介绍、重复标题或解释性段落；必要说明放在悬停提示或按需帮助中。保留实际查询状态、更新时间和清晰的错误反馈。

此应用关注 DNS 配置入口、解析结果和系统路由接口。无需实现完整 DNS 转发链、CNAME 追踪、Clash 上游追踪、代理规则分析或代理出口检测。`127.0.0.1` 就可以是显示的 DNS 入口，应用无需继续追踪其背后的转发行为。

## 手动查询与域名配置

- 打开面板时读取当前网络配置并展示已有结果，不自动查询域名或 IP 归属地。
- 点击单行查询按钮，只查询该域名；点击“全部查询”，查询当前列表中的所有域名。
- 修改 DNS、网络切换或应用启动时不自动扫描。网络变化后可以更新配置，并把旧查询结果标记为待刷新。
- 支持添加、编辑、删除域名，并在本机持久化。初次使用时填充默认列表，后续不得覆盖用户修改。
- 默认域名：`www.google.com`、`www.youtube.com`、`github.com`、`chatgpt.com`、`www.baidu.com`、`www.bilibili.com`、`km.sankuai.com`。
- 批量查询采用有限并发；每个域名独立显示等待、查询中、成功或失败，一个域名超时不能阻塞其他结果。处理连续点击及取消，防止旧查询覆盖新结果。

## DNS 修改

修改对象是用户选定的网络服务，例如 Wi-Fi 或以太网。界面应明确显示服务名称和接口，内部用稳定的 service ID 定位。

“设为 127.0.0.1”将该服务的手动 DNS 地址列表替换为仅 `127.0.0.1`。“恢复自动”移除该服务的手动 DNS 地址覆盖，让系统继续使用网络等来源提供的 DNS；它不恢复历史自定义列表，也不代表系统没有 DNS。仅更新 DNS 服务器地址字段，保留搜索域等其他配置。

推荐使用 `SystemConfiguration` 与 `Authorization Services`：通过 `SCPreferencesCreateWithAuthorization` 创建授权配置会话，读取并修改选定服务的 DNS 协议配置，然后提交并应用。应用以普通用户权限运行，由系统在需要时完成授权。以独立、非 App Sandbox 的 `.app` 直接分发作为本版目标。

写入后回读持久配置及实际生效的解析器，再显示结果。区分取消授权、保存失败、保存成功但应用失败，以及手动配置已改变但仍有 VPN 等解析器生效。开发、启动和自动化测试均不得擅自修改本机 DNS；真实修改由用户点击对应操作触发。

## 查询实现

| 数据 | 建议实现 | 展示边界 |
| --- | --- | --- |
| 当前 DNS | 读取 `scutil --dns`，保留默认、按域名及按接口的配置 | 标为 DNS 配置入口；多台服务器时展示配置列表，不猜测单次请求的实际响应者 |
| 域名 IP | `DNSServiceGetAddrInfo` 异步查询 IPv4／IPv6 | 使用系统解析器；包含超时、取消和查询资源释放 |
| 路由接口 | 对每个 IP 分别查询系统路由，如 `/sbin/route -n get` | 显示 `en0`、`utun…` 等接口，不推断最终代理或直连 |
| 配置变化 | `SCDynamicStore` 与 `NWPathMonitor` | 仅更新配置及结果的新旧状态，不触发扫描 |
| 域名列表 | `UserDefaults` 或等价轻量本地存储 | 无需后端服务或数据库 |

系统 DNS API 不会返回完整转发路径。查询耗时包含本机调度及缓存，不应标成上游 DNS 网络延迟。IPv6 无记录不等同于整个域名查询失败。调用系统程序时使用明确的可执行文件路径和参数数组，不拼接 shell 命令。

## IP 归属地

原始需求参考 [BrowserLeaks IP 页面](https://browserleaks.com/ip/38.181.81.192)。首版使用 [DB-IP Free API](https://db-ip.com/api/free) 查询国家、省／州和城市，并提供 BrowserLeaks 查看入口。

已核查免费接口 `https://api.db-ip.com/v2/free/{ip}` 可以返回城市级数据，官方额度为每日 500 次。免费接口不承诺 ASN、运营商或坐标。实现时保留服务返回错误和限流状态，避免使用抓取 BrowserLeaks HTML 的方式。

同一公网 IP 去重查询，归属地可缓存 24 小时，与 DNS 结果分别管理。私网、回环、链路本地和已识别的 Fake-IP／保留地址不发送到公网归属地接口；无法证明是 Fake-IP 时应准确标为保留地址或疑似虚拟地址。位置显示为“IP 归属地”，不表述成精确机房或实际连接节点。

## 原生界面与工程

使用 Swift、SwiftUI 和 Xcode 工程。目标为 macOS 26+，使用系统原生 Liquid Glass API、菜单、按钮、表单和 `MenuBarExtra` 的窗口样式。遵循系统的深浅色、减少透明度和辅助功能设置，避免多层玻璃叠加影响文本可读性。无需 WebView、Electron 或网页 UI。

创建可在 Xcode 中直接打开、选择 My Mac 后运行的项目，并提供可重复执行的命令行构建方式及独立 `.app` 产物。本机在 2026-11-30 检查到 Xcode 26.6，位于 `/Applications/Xcode.app`；实施时核实实际 SDK 和工具链。使用当前可用的原生设计能力，不为了升级工具链中断开发或擅自修改系统环境。

## 验证与交付

验证重点包括配置解析、IPv4／IPv6、IP 类型判断、域名增删改与持久化、单项及批量手动查询、取消及超时、网络变化后的旧结果处理，以及 DNS 写入时保留无关字段。DNS 配置写入应通过可替换接口测试授权、取消和部分失败情形；不通过自动修改本机网络来完成测试。

交付时应完成实际构建和原生界面检查，提供可运行的 `.app`，并记录已完成、未完成及实际验证的范围。README 中的安装和操作说明要适合第一次开发 macOS 应用的用户独立阅读。

## 参考

- [SwiftUI Liquid Glass](https://developer.apple.com/documentation/TechnologyOverviews/adopting-liquid-glass)
- [MenuBarExtra](https://developer.apple.com/documentation/swiftui/menubarextra)
- [系统网络 API 选择](https://developer.apple.com/documentation/technotes/tn3151-choosing-the-right-networking-api)
- [SCPreferencesCreateWithAuthorization](https://developer.apple.com/documentation/systemconfiguration/scpreferencescreatewithauthorization(_:_:_:_:))
- [DB-IP Free API](https://db-ip.com/api/free)
