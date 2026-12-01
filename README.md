# DNS Viewer

DNS Viewer 是 macOS 26+ 原生菜单栏工具，使用 Swift 6、SwiftUI、AppKit 原生菜单栏面板和系统 Liquid Glass 组件。界面采用统一的原生弹出面板背景、网站图标、卡片和地址分组，顶部操作区和底部工具区固定。应用可直接构建运行，无第三方代码依赖。

## 打开和使用

本机已构建的应用位于 `dist/DNS Viewer.app`。在 Finder 中双击它，或在终端执行：

```bash
open '/Users/shun/project/github/spe-shun/dns-viewer/dist/DNS Viewer.app'
```

应用启动后常驻屏幕顶部菜单栏，不显示 Dock 图标。点击 D 形节点图标打开面板。可以把 `.app` 复制到“应用程序”文件夹；使用时只保留一个运行实例。

1. 顶部选择 Wi-Fi 或以太网等网络服务。首次读取优先选中当前主接口对应的服务；服务名称后显示接口，内部通过稳定的 service ID 定位。
2. 点击域名右侧的刷新按钮查询一行，或点击“全部查询”。结果默认显示前两个 IP，可展开其余地址。相同地址族、接口和归属地按组显示一次；不同 IP 均保留。域名下方显示这份结果距今几分钟、几小时或几天；点击 IP 数量可查看完整查询日期、时间、耗时和当时的 DNS 配置入口。相对时间只在打开面板、展开结果、打开详情或查询完成时更新，不使用后台定时器。相同的归属地服务错误在面板底部集中提示。外链图标打开对应 IP 的 BrowserLeaks 页面。
3. 点击“添加域名”，在列表内输入；点击每行右侧铅笔可直接编辑，按 Enter 或勾号保存，按 Escape 或叉号取消。编辑卡片内的“删除域名”会在原位置显示确认操作。所有增删改都在主面板内完成；点击外部收起面板后，未保存草稿仍保留，再次打开可继续。列表自动保存在本机，包括用户清空后的空列表。首次默认项为 `www.google.com`、`www.youtube.com`、`github.com`、`chatgpt.com`、`www.baidu.com`、`www.bilibili.com`、`km.sankuai.com`。只接受域名，不接受 URL、端口或路径；国际化域名使用 Punycode。
4. 查询结果保存在本机，退出或重启应用后会恢复，不自动过期。新查询期间继续展示上一次的结果和时间，成功得到新结果后才覆盖；失败或取消会显示对应状态，并保留旧结果。查询中可取消一行或全部任务。网络配置变化会取消旧请求，并将已有结果标为“待刷新”；重启后也会将历史结果的配置与当前配置比较。修改域名或删除该行会清除对应历史结果。启动、打开面板、切换网络、刷新配置和修改 DNS 都不会自动执行 DNS 解析、路由或归属地查询。网站图标是独立的按需加载项，打开面板展示域名时可能访问对应网站。
5. 面板根据所在显示器的可用区域限制宽高，最多 480×560 点。域名列表、行内编辑和结果在中间区域滚动，顶部操作区和底部工具区固定；底部更多菜单提供归属地服务链接、BrowserLeaks 入口和退出操作。

“DNS 配置入口”表示系统已配置的服务器列表，不能据此确定某次查询实际由哪台服务器响应。点击信息按钮可查看默认、按域名、按接口等解析器配置。`utun…` 只表示系统返回的路由接口，不能证明某个代理出口。显示的耗时包含本机调度、缓存、路由与归属地查询，不是上游 DNS 网络延迟。

## 修改 DNS

选中服务后，点击右侧滑杆图标打开“DNS 设置”菜单。“设为 127.0.0.1”将其手动 DNS 地址列表替换为仅 `127.0.0.1`；“恢复自动”只移除手动地址覆盖，保留搜索域等其他字段。恢复自动不会恢复以前的自定义列表，也不意味着系统不再使用 DNS。将地址设为回环前，应确保本机已有可用的 DNS 服务。

菜单会记住所显示的服务；若操作前服务已变化或消失，则提示重新打开菜单，不会改写自动切换后的另一个服务。写入由按钮触发，通过 SystemConfiguration 和 Authorization Services 申请系统网络配置权限；系统可能要求管理员授权。应用以普通用户权限运行。保存并应用后，应用重新读取持久配置与系统解析器，分别报告授权取消、保存失败、保存成功但应用失败，以及回读不一致或失败。VPN 等解析器可能继续生效，界面会展示回读到的配置。回读失败时不会继续把旧快照标为当前配置。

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

原生检查工具无法直接选中菜单栏图标时，可先退出已有实例，再使用下面的开发参数。辅助窗口显示实际使用的菜单栏图标，并提供“打开菜单栏面板”按钮，调用与状态栏图标相同的操作，展示实际使用的 NSPanel。辅助模式会向标准输出记录面板与屏幕的几何边界，不包含网络信息或凭据。该参数本身不发起 DNS/IP 查询或修改配置；打开面板后可按需加载网站图标。普通启动不显示辅助窗口。

```bash
open 'dist/DNS Viewer.app' --args --inspect-menu
```

## 性能检查

可对已经运行的本仓库应用做只读采样。先用 `pgrep -fl 'DNS Viewer.app/Contents/MacOS/DNS Viewer'` 找到 PID，再执行下面的命令，将 `12345` 替换为实际 PID，输出目录使用新的绝对路径：

```bash
python3 scripts/sample-performance.py --pid 12345 --duration 60 --interval 1 \
  --output-dir /Users/shun/project/github/spe-shun/dns-viewer/build/performance/check-1 \
  --footprint
```

脚本不会启动应用、操作界面或发起查询。它只接受本仓库生成的应用进程，输出 CPU、RSS 和可选的 physical footprint；RSS 与 physical footprint 是不同指标，不能混用。分别记录操作期间、展开结果静置、收起面板三个场景，比较时保留 PID 和版本。卡死现场可用 `sample <PID> 3 1 -file build/performance/hang.txt` 保存主线程栈。

## 实现和数据

- `Sources/DNSViewer/` 保存原生界面和应用入口，`DNSViewer.xcodeproj` 是可直接运行的工程。`MenuBarIcon.swift` 绘制专用 D 形节点菜单栏图标，使用 18 点模板图像，由系统适配深浅色和选中状态；`VisualIdentity.swift` 绘制网络徽章，`SiteIconView.swift` 展示网站图标和默认图；`NativeMenuButton.swift` 只在点击时构造 AppKit 菜单，菜单关闭后才执行操作。面板中的域名列表使用普通 `VStack`，避免菜单桥接与延迟布局的更新反馈。
- `Sources/DNSViewerCore/` 保存可单独测试的模型、域名存储、系统查询、配置事务和监控；`Package.swift` 提供本地库和测试入口。
- DNS 使用两个独立的 `DNSServiceGetAddrInfo` 请求收集 IPv4 和 IPv6，各有 7 秒超时并在取消后释放资源。一个地址族没有记录不影响另一族成功；超时可能产生带警告的部分结果。
- 每个 IP 使用参数数组调用 `/sbin/route -n get`，IPv6 带 `-inet6`，3 秒超时。`/usr/sbin/scutil --dns` 保留所有解析器分组，读取超时为 5 秒。
- 域名并发最多 3 项，每个域名的 IP 补充查询最多 3 项。同一公网 IP 的归属地请求合并，成功结果在本机缓存 24 小时；账号服务按供应商和凭据摘要隔离缓存及限流，DB-IP 的旧封禁状态不会影响新账号。网络观察只更新配置和结果新旧状态。
- 域名列表、查询结果及归属地缓存使用应用自己的 UserDefaults。每个域名保留最近一份结果，包括全部地址、接口、归属地、警告、时间、耗时及查询时的 DNS 配置；结果没有保留期限，也不受归属地接口的 24 小时请求缓存期限影响。正在执行或排队的任务不会恢复为运行中，进程中断时恢复此前保存的终态记录。损坏的存储会显示错误，启动时不会静默覆盖。

网站图标在展示已保存域名时加载，输入尚未保存的域名不会触发请求。应用先访问对应网站的 `/favicon.ico`，必要时读取首页声明的图标地址；获取失败、格式不支持或没有图标时显示统一的地球图标。加载最多并发 2 项，每个请求限时 5 秒，下载大小受限，解码后缩为最多 64 像素的 PNG；成功缓存 7 天、失败缓存 1 小时，避免反复开关面板时重复请求。缓存位于本机 Caches 下的 `com.speshun.dns-viewer/site-icons`。图标下载使用独立、无登录凭据和 Cookie 的会话，不能据此更新 DNS 或归属地查询结果。

归属地优先使用已配置的 [Proxycheck v3](https://proxycheck.io/api/) 账号，显示国家、省／州和城市；已有 IPinfo Token 时可使用 [IPinfo Lite](https://ipinfo.io/developers/lite-api) 作为国家级备用。未配置账号时才使用 [DB-IP Free](https://db-ip.com/api/free)。没有加入节点风险、ASN、代理出口等额外功能。归属地不代表精确机房或实际连接节点。

本机已复用原节点检测应用的 Proxycheck 账号。凭据保存在系统钥匙串服务 `com.speshun.dns-viewer.ip-location`，仅在手动查询时读取，不写入源码、UserDefaults、构建产物或日志。开发环境也可通过 `PROXYCHECK_API_KEY`／`IPINFO_TOKEN` 提供凭据。钥匙串访问失败会明确提示，不会悄悄转用未登录接口。

若在同一开发机重新安装或迁移凭据，可让构建后的应用读取已有配置文件；命令参数只有路径，不携带密钥。本地临时签名重新构建后也应重新导入，以更新当前版本对本应用专用钥匙串条目的访问权限。查询时不会弹出阻塞任务的钥匙串授权窗口；读取受限会提示重新导入。导入只读取 `mihomoProbe.proxycheckKey` 和 `mihomoProbe.ipinfoToken`，不会修改源配置、发起查询或改动 DNS：

```bash
'dist/DNS Viewer.app/Contents/MacOS/DNS Viewer' --import-location-credentials \
  '/Users/shun/project/github/spe-shun/bare-nestjs/config.local.json'
```

HTTP 请求超时为 6 秒，资源总超时为 8 秒。限流会退避，不在后台自动重试。错误反馈不包含认证 URL 或密钥；账号请求禁止跟随重定向。
私网、回环、链路本地、共享和已识别的保留地址不会发给公网归属地接口。`198.18.0.0/15` 标为基准测试保留地址，不武断认定为 Fake-IP。公网 IP 的 BrowserLeaks 链接只在用户点击时打开；应用不抓取该网站。

## 验证记录

2026-11-30 已完成 Release 双架构构建、本地签名校验和离线自动化测试。测试覆盖配置分组解析、DNS 地址字段替换与其他字段保留、授权取消和部分失败、IP 分类、双栈结果合并、归属地缓存与共享请求、限流、域名持久化、有限并发、取消与旧请求隔离、网络变化后的结果失效。

真实只读检查读取到 6 个网络服务、8 个解析器，当前 DNS 配置入口为 `127.0.0.1`，主接口为 Wi-Fi `en0`。手动查询 Google 返回 8 个 IPv4，路由均为 `utun1024`；本次系统没有返回 IPv6。立即取消与极短超时均正常结束。IPv6 数据处理通过替身测试覆盖，但本机本次网络未验证真实 IPv6 成功结果。

早期版本只检查了普通宿主窗口，漏掉了 MenuBarExtra 内的 sheet 会随菜单收起、无法编辑的问题。当时改用原生状态栏面板及独立 NSWindow 编辑器，并通过真实弹出面板验证添加、编辑、保存、输入校验、切换应用后草稿保留、菜单收起后窗口保留、Command-A 全选、Command-Z 撤销和 Escape 取消，以及结果预览和全部地址展开。测试域名已删除，原有列表保留。未点击任何 DNS 写入按钮；系统授权弹窗及真实写入后的网络行为仍未实测。

此前 DB-IP Free 在当前网络返回 `TEMPORARY_BLOCKED`。现已导入既有 Proxycheck 账号并在应用内手动查询成功：Google 的 8 个 IP 返回 United States · California · Mountain View。凭据未输出或落入仓库，原节点检测应用的配置未修改。

针对后续反馈的屏幕越界，已将菜单面板改为有明确尺寸约束的 NSPanel，并以实际显示器的 visibleFrame 和安全区域定位。小屏、负坐标副屏、上下排列屏幕、隐藏锚点等几何用例通过；本机实际外框为 480×560 点，已核对完全处于可用屏幕内。原生检查确认展开 8 个地址不改变外框大小、内部滚动可访问末尾域名，底部操作始终在面板内。

2026-11-30 后续卡死现场采样显示：CPU 98.9%，physical footprint 3.7 GB，主线程持续停留在 SwiftUI 视图事务和菜单适配更新中。已将菜单改成点击时才创建的原生 NSMenu，并移除列表的延迟布局与重复分组计算。新版完成 5 分钟连续观测，期间验证打开菜单、编辑输入和保存、全部查询、展开地址、内部滚动及面板收起：平均 CPU 0.8%，1 秒采样区间峰值 23.8%，结束时 physical footprint 52.3 MB、峰值 53.6 MB。独立线程采样显示主线程正常等待事件，未再出现该更新循环。原始证据保存在本地 `build/performance/hang-before.txt`、`build/performance/final-interaction/` 和 `build/performance/final-foreground-sample.txt`，不提交进仓库；这些结果代表本次观测窗口。

新版还通过了 DNS 菜单打开期间服务变化的替身回归测试，并重新完成 Release 双架构构建和离线测试。该轮使用本地装饰性域名图标；当前版本已改为上文说明的网站图标按需加载。未操作任何真实 DNS 写入入口。

本轮将面板背景改为统一的原生 popover 材质，保留按钮的 Liquid Glass 样式，并固定顶部和底部。新增、编辑、校验与删除确认均已合并进列表，独立编辑窗口已移除。原生检查验证了 Enter 保存、连续保存后再次编辑、错误提示、一次点击删除确认、Escape 分层取消，以及展开真实查询结果后的滚动边界；测试域名已经清理。Google、YouTube、百度和哔哩哔哩图标在应用中成功加载，其余获取失败的站点显示默认图标。仅加载网站图标时，各行仍保持未查询；点击查询后才生成解析结果。网站图标的并发、缓存、超时、下载限制、重定向、取消和多帧 ICO 选择均有离线测试；完整离线测试与 Release 双架构构建通过。图标加载与行内编辑期间的 3 分钟采样平均 CPU 为 0.8%，结束时 physical footprint 为 37.5 MB，本次未再出现更新循环；证据位于 `build/performance/inline-icons/`。本轮未修改系统 DNS。

本版不实现完整 DNS 转发链、CNAME 追踪、Clash 上游适配、代理规则或代理出口分析。

2026-12-01 修正顶部网络选择箭头与 DNS 设置按钮的垂直错位：两个控件共用同一行和 30 点高度，DNS 地址保留在下一行。Release 双架构构建及本地签名校验通过。本轮原生界面检查工具持续报告 Mac 正在锁定，尚未完成修复后的实机截图与菜单交互复核。

同日增加查询结果持久保存与按需计算的相对时间。完整离线测试通过，覆盖全部结果字段回读、损坏存储、重启恢复、失败及取消保留旧结果、逐项成功覆盖、重命名和删除清理、迟到回调隔离、首次配置比对及时间显示边界。另用独立进程写入隔离的测试偏好设置并退出，再由新进程构造 AppModel，确认完整结果能从本地恢复，测试数据随后清理；证据位于本地 `build/persisted-results/process-check.log`。Release 双架构构建与本地签名校验通过。原生界面检查仍受上述锁定状态阻挡；这轮没有完成实机截图或真实点击查询后重启的检查，也没有执行真实 DNS 写入。

## 参考

- [SwiftUI Liquid Glass](https://developer.apple.com/documentation/TechnologyOverviews/adopting-liquid-glass)
- [MenuBarExtra](https://developer.apple.com/documentation/swiftui/menubarextra)
- [SystemConfiguration 授权配置](https://developer.apple.com/documentation/systemconfiguration/scpreferencescreatewithauthorization(_:_:_:_:))
- [DB-IP Free API](https://db-ip.com/api/free)
