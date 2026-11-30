# DNS Viewer

DNS Viewer 是 macOS 26+ 原生菜单栏工具，使用 Swift 6、SwiftUI、AppKit 原生菜单栏弹出面板和系统 Liquid Glass 按钮。应用已实现并可直接构建运行，无第三方代码依赖。

## 打开和使用

本机已构建的应用位于 `dist/DNS Viewer.app`。在 Finder 中双击它，或在终端执行：

```bash
open '/Users/shun/project/github/spe-shun/dns-viewer/dist/DNS Viewer.app'
```

应用启动后常驻屏幕顶部菜单栏，不显示 Dock 图标。点击网络图标打开面板。可以把 `.app` 复制到“应用程序”文件夹；使用时只保留一个运行实例。

1. 顶部选择 Wi-Fi 或以太网等网络服务。首次读取优先选中当前主接口对应的服务；服务名称后显示接口，内部通过稳定的 service ID 定位。
2. 点击域名右侧的刷新按钮查询一行，或点击“全部查询”。结果默认显示前两个 IP，可展开其余地址。相同地址族、接口和归属地按组显示一次；不同 IP 均保留。相同的归属地服务错误在面板底部集中提示。外链图标打开对应 IP 的 BrowserLeaks 页面；点击 IP 数量查看查询时间、耗时和当时的 DNS 配置入口。
3. 点击“添加域名”新增；每行的更多菜单提供编辑、删除。添加和编辑使用独立原生窗口，菜单栏面板收起或切换应用后仍保留草稿。再次打开编辑入口会前置已有窗口，不会覆盖尚未保存的输入。列表自动保存在本机，包括用户清空后的空列表。首次默认项为 `www.google.com`、`www.youtube.com`、`github.com`、`chatgpt.com`、`www.baidu.com`、`www.bilibili.com`、`km.sankuai.com`。只接受域名，不接受 URL、端口或路径；国际化域名使用 Punycode。
4. 查询中可取消一行或全部任务。新查询会清除该行上一次的结果；网络配置变化会取消旧请求，并将已有结果标为“待刷新”。启动、打开面板、切换网络、刷新配置和修改 DNS 都不会自动查询域名或归属地。
5. 底部更多菜单提供 DB-IP 署名链接、BrowserLeaks 入口和退出操作。

“DNS 配置入口”表示系统已配置的服务器列表，不能据此确定某次查询实际由哪台服务器响应。点击信息按钮可查看默认、按域名、按接口等解析器配置。`utun…` 只表示系统返回的路由接口，不能证明某个代理出口。显示的耗时包含本机调度、缓存、路由与归属地查询，不是上游 DNS 网络延迟。

## 修改 DNS

选中服务后，打开右侧“DNS 设置”菜单。“设为 127.0.0.1”将其手动 DNS 地址列表替换为仅 `127.0.0.1`；“恢复自动”只移除手动地址覆盖，保留搜索域等其他字段。恢复自动不会恢复以前的自定义列表，也不意味着系统不再使用 DNS。将地址设为回环前，应确保本机已有可用的 DNS 服务。

写入由按钮触发，通过 SystemConfiguration 和 Authorization Services 申请系统网络配置权限；系统可能要求管理员授权。应用以普通用户权限运行。保存并应用后，应用重新读取持久配置与系统解析器，分别报告授权取消、保存失败、保存成功但应用失败，以及回读不一致或失败。VPN 等解析器可能继续生效，界面会展示回读到的配置。回读失败时不会继续把旧快照标为当前配置。

开发和自动化测试没有执行任何真实 DNS 修改。真实写入只由使用者点击上述按钮触发。

## 用 Xcode 运行

本机验证工具链为 Xcode 26.6（17F113）、macOS 26.5 SDK、Swift 6.3.3。

1. 双击 `DNSViewer.xcodeproj`，或执行下列命令。
2. 在 Xcode 顶部选择 `DNSViewer` scheme 和 `My Mac`。
3. 点击运行按钮（或按 Command-R），再到屏幕顶部菜单栏打开应用。
4. 用 Xcode 的停止按钮结束调试。独立运行的 `.app` 可从自身底部菜单退出。

```bash
open '/Users/shun/project/github/spe-shun/dns-viewer/DNSViewer.xcodeproj'
```

工程默认使用本地临时签名，不需要填写开发团队；关闭 App Sandbox，启用 Hardened Runtime。当前产物供本机运行，未使用 Developer ID 签名或提交 Apple 公证。

## 命令行构建和测试

在仓库目录执行：

```bash
cd /Users/shun/project/github/spe-shun/dns-viewer
./scripts/test.sh
./scripts/build.sh
open 'dist/DNS Viewer.app'
```

构建脚本执行 Release `xcodebuild`，生成包含 arm64 和 x86_64 的独立应用，并核验签名。产物输出到 `dist/DNS Viewer.app`；中间文件在 `build/DerivedData`，均被 Git 忽略。测试使用 Swift Testing，默认不访问公网，不申请网络配置授权，不修改系统 DNS。

可选只读联网检查需显式启用，会查询 `www.google.com`、系统路由，并向 DB-IP 请求一次 `8.8.8.8` 的归属地。公网服务不可用时该项会失败，不影响离线测试：

```bash
DNS_VIEWER_LIVE_TESTS=1 swift test --filter 'LiveQuerySmokeTests|SystemDNSCancellationTests'
```

原生检查工具无法直接选中菜单栏图标时，可先退出已有实例，再使用下面的开发参数。辅助窗口仅提供“打开菜单栏面板”按钮，调用与状态栏图标相同的操作，展示真实 NSPopover；不再用普通窗口模拟面板。该参数不发起查询或修改配置，普通启动不显示辅助窗口。

```bash
open 'dist/DNS Viewer.app' --args --inspect-menu
```

## 实现和数据

- `Sources/DNSViewer/` 保存原生界面和应用入口，`DNSViewer.xcodeproj` 是可直接运行的工程。
- `Sources/DNSViewerCore/` 保存可单独测试的模型、域名存储、系统查询、配置事务和监控；`Package.swift` 提供本地库和测试入口。
- DNS 使用两个独立的 `DNSServiceGetAddrInfo` 请求收集 IPv4 和 IPv6，各有 7 秒超时并在取消后释放资源。一个地址族没有记录不影响另一族成功；超时可能产生带警告的部分结果。
- 每个 IP 使用参数数组调用 `/sbin/route -n get`，IPv6 带 `-inet6`，3 秒超时。`/usr/sbin/scutil --dns` 保留所有解析器分组，读取超时为 5 秒。
- 域名并发最多 3 项，每个域名的 IP 补充查询最多 3 项。同一公网 IP 的归属地请求合并，成功结果在本机缓存 24 小时。网络观察只更新配置和结果新旧状态。
- 域名列表及归属地缓存使用应用自己的 UserDefaults。域名结果只在本次运行内保留。损坏的域名存储会显示错误，启动时不会用默认列表静默覆盖。

[DB-IP Free](https://db-ip.com/api/free) 提供国家、省／州和城市，官方免费额度为每日 500 次，不保证 ASN、运营商或坐标。归属地并不代表精确机房或实际连接节点。HTTP 请求超时为 6 秒，资源总超时为 8 秒；服务限流或临时封禁时退避，不在后台自动重试。失败摘要旁的信息按钮可查看完整服务错误。

私网、回环、链路本地、共享和已识别的保留地址不会发给公网归属地接口。`198.18.0.0/15` 标为基准测试保留地址，不武断认定为 Fake-IP。公网 IP 的 BrowserLeaks 链接只在用户点击时打开；应用不抓取该网站。

## 验证记录

2026-11-30 已完成 Release 双架构构建、本地签名校验和离线自动化测试。测试覆盖配置分组解析、DNS 地址字段替换与其他字段保留、授权取消和部分失败、IP 分类、双栈结果合并、归属地缓存与共享请求、限流、域名持久化、有限并发、取消与旧请求隔离、网络变化后的结果失效。

真实只读检查读取到 6 个网络服务、8 个解析器，当前 DNS 配置入口为 `127.0.0.1`，主接口为 Wi-Fi `en0`。手动查询 Google 返回 8 个 IPv4，路由均为 `utun1024`；本次系统没有返回 IPv6。立即取消与极短超时均正常结束。IPv6 数据处理通过替身测试覆盖，但本机本次网络未验证真实 IPv6 成功结果。

首轮只检查了普通宿主窗口，漏掉了 MenuBarExtra 内的 sheet 会随菜单收起、无法编辑的问题。本轮改用原生状态栏弹出面板及独立 NSWindow 编辑器，并通过真实弹出面板验证添加、编辑、保存、输入校验、切换应用后草稿保留、菜单收起后窗口保留、Command-A 全选、Command-Z 撤销和 Escape 取消，以及结果预览和全部地址展开。测试域名已删除，原有列表保留。未点击任何 DNS 写入按钮；系统授权弹窗及真实写入后的网络行为仍未实测。

当前网络的 DB-IP Free 请求返回 `TEMPORARY_BLOCKED`，因此真实归属地成功响应尚未验证。应用正确显示该错误，模拟成功、错误及限流路径已经测试。该服务限制不影响 DNS 地址和系统路由的展示。

本版不实现完整 DNS 转发链、CNAME 追踪、Clash 上游适配、代理规则或代理出口分析。

## 参考

- [SwiftUI Liquid Glass](https://developer.apple.com/documentation/TechnologyOverviews/adopting-liquid-glass)
- [MenuBarExtra](https://developer.apple.com/documentation/swiftui/menubarextra)
- [SystemConfiguration 授权配置](https://developer.apple.com/documentation/systemconfiguration/scpreferencescreatewithauthorization(_:_:_:_:))
- [DB-IP Free API](https://db-ip.com/api/free)
