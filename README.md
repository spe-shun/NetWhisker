# NetWhisker · 巡网猫

NetWhisker 是一款 macOS 26 原生网络监控应用。打开主窗口可以查看当前 Mac 的上下行流量、接口和默认网关，分别跟踪多个网址的 HTTPS 成功率。点菜单栏的猫须可以查看摘要、切换 DNS 或打开主窗口。网络环境、网速、目标检测和 DNS 工具可独立开关。

![NetWhisker 监控概览，使用示例网络和流量数据](docs/images/overview.png)

## 安装

在 [Releases](https://github.com/spe-shun/NetWhisker/releases) 下载 `NetWhisker.dmg`，打开后将应用拖入「应用程序」，从 Finder 启动。应用和 WidgetKit 扩展均包含 Apple Silicon 和 Intel 架构。本机发布包使用临时签名，尚未经过 Apple 公证。

从 DNS Viewer 升级时，先退出旧应用，再打开 NetWhisker。首次启动会导入已有域名、查询结果、监控设置及网站图标。同名新设置优先。使用过旧版归属地账号的用户需在新设置中手动填写一次。需要登录时启动，可在新应用「通用设置」中开启。

## 监控

| 模块 | 数据来源和更新方式 |
| --- | --- |
| 实时网速 | 从活动物理接口的收发字节差计算吞吐量。默认只在主窗口或菜单可见时每 2 秒采一次，持续模式在后台每 5 秒采一次，并在菜单栏显示上下行速率。曲线保留最近 30 个样本。 |
| 网络环境 | 由系统网络变化事件驱动，显示服务、接口、本机 IPv4／IPv6、默认网关和 DNS。切网、休眠和恢复时重新建立网速基线。 |
| 目标可用性 | 可保存多个 HTTPS 网址，单独检测、全部检测或开启定时检测。每行显示最近结果、请求耗时和近一小时的成功次数与总次数。HTTP HEAD 响应为 2xx 计为成功，超时、连接失败和其他状态码计为失败，已取消的请求不计入统计。 |
| DNS 工具 | 选择网络服务后，可将手动 DNS 设为本机回环地址或恢复自动。系统配置仅在点击对应操作时写入。域名查询、路由和 IP 归属地均需手动触发。域名支持行内添加、编辑或删除，结果和网站图标保存在本机。全新安装从空列表开始。 |

在「目标可用性」可输入完整 HTTPS 网址，也可直接输入域名或带路径的域名，应用会补上 `https://`。点铅笔可就地修改或删除。默认只做手动检测，开启定时检测后，默认每 60 秒发起一轮，单个请求超时 8 秒，同时检测 2 个网址。点定时开关旁的设置按钮可选择 15 秒至 15 分钟的间隔、3 至 30 秒的超时和 1、2 或 4 个并发请求。修改超时或并发数后，新启动的请求使用新值。网址和设置会保留，旧版保存的网址与定时开关会自动迁移。暂停定时检测会取消未完成的请求，已完成的样本在本次运行期间保留至各自满一小时。概览、菜单栏和桌面组件按所有网址的成功请求数除以已完成请求数计算成功率。

主窗口与菜单栏的 DNS 工具共用服务配置和域名列表。服务卡分别列出所选网络服务的手动设置和系统解析器地址，信息按钮可查看具体解析器。点击域名行的铅笔可就地编辑或删除，展开结果可查看并复制完整的 IPv4、IPv6 地址。菜单栏底部保留添加和批量查询入口。展开「查询设置」可调整 DNS 解析超时（3 至 30 秒，默认 7 秒）和同时查询的域名数（1 至 6，默认 3）。解析超时仅适用于等待 IPv4 和 IPv6 地址，路由和归属地各自计时。

菜单栏的三根须迹共用一个轮廓，末端随监控状态变化。圆点表示系统报告路径可用，问号表示尚无确定状态。叹号表示当前网络上至少一个定时检测网址最近一次失败，叉号表示系统明确报告没有可用路径，双竖线表示当前监测暂停。上传、下载均为零时，图标仍按系统路径状态显示。

## 桌面组件

在桌面打开「编辑小组件」，搜索 NetWhisker，添加小号或中号「巡网猫 · 网络监控」。组件显示主应用的最近快照，可点击进入监控概览。普通样本最多约每五分钟提交一次，首次样本、模块开关或网络变化可提前提交，桌面刷新时间由 WidgetKit 调度。网速样本超过 15 分钟标为过期。目标可用性样本的有效期取 15 分钟与两个检测间隔中的较大值。组件只读快照，不在桌面上额外采集或探测。

## 构建与验证

使用 Xcode 26 和 macOS SDK，从仓库根目录执行以下命令。也可以用 Xcode 打开 `NetWhisker.xcodeproj`，选择 `NetWhisker` scheme。

```bash
./scripts/test.sh
./scripts/build.sh
./scripts/package-dmg.sh --skip-build
(cd dist && shasum -a 256 -c NetWhisker.dmg.sha256)
open dist/NetWhisker.app
```

Release 应用和安装包输出到 `dist/`。打包脚本会只读挂载 DMG，检查签名、嵌入扩展、程序一致性和安装目录快捷方式。设置 `NETWHISKER_DEVELOPMENT_TEAM` 可使用本机的开发签名身份。测试默认离线，DNS 写入和登录项操作使用替身。需要实网 DNS 测试时，可用 `NETWHISKER_LIVE_TESTS=1 swift test --filter LiveQuerySmokeTests` 单独运行。

测量通过本仓库构建并运行的应用时，将实际 PID 代入下列命令。脚本从累计 CPU 时间计算平均占用，并单独记录 macOS 的 physical footprint。

```bash
python3 scripts/sample-performance.py --pid 12345 --duration 60 --interval 1 \
  --output-dir "$PWD/build/performance/idle" --footprint
```

在 Apple M4 Pro、macOS 26.2 上，2.0 的 Release 构建通过 173 项离线测试。一次包含首次升级迁移的 60 秒后台冷启动实测中，主窗口和菜单均收起，网速仅在界面可见时采集，HTTPS 检测关闭。主进程平均 CPU 为 0.333%，结束时 physical footprint 为 14.5 MiB，进程峰值为 15.6 MiB。

## 数据与权限

域名、查询结果和设置保存在 NetWhisker 的本机偏好中。网站图标在用户添加或更改域名时获取一次，之后仅在明确点击「重新获取图标」时更新。桌面扩展只读专用快照域。应用使用 Swift、AppKit、SwiftUI、Charts、SystemConfiguration 和 WidgetKit，无第三方运行时依赖。

DNS 解析和切换无需账号。手动查询公网 IP 归属地时，未填写密钥会使用 DB-IP Free。私网、回环及保留地址在本机分类。需要使用自己的账号时，在主窗口的「通用设置 → IP 归属地」填写并保存，可随时替换或移除。主窗口和菜单栏的 DNS 工具页都可点击钥匙图标直达设置。两项均配置时优先使用 proxycheck.io，查询未取得结果时再尝试 IPinfo Lite。

- **proxycheck.io** 提供国家、地区和城市信息。在官网用邮箱注册，然后从 Dashboard 复制 API Key。[申请 API Key](https://proxycheck.io/pricing/) · [打开 Dashboard](https://proxycheck.io/dashboard/)
- **IPinfo Lite** 提供国家级归属地。注册账号后，从 Lite 控制台复制 Access Token。[注册 IPinfo](https://ipinfo.io/signup) · [打开 Lite 控制台](https://ipinfo.io/dashboard/lite)

密钥以明文存放在当前 Mac 用户的 `~/Library/Application Support/com.speshun.netwhisker/credentials/locations.json` 中，目录权限为 `0700`、文件权限为 `0600`。打开设置和保存密钥均不会向服务商发送请求。升级后，NetWhisker 不再访问系统钥匙串中的旧密钥。
