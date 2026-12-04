# NetWhisker

[简体中文](README.zh-CN.md)

NetWhisker is a native network monitor for macOS 26. See upload and download speeds in the menu bar, inspect the connection your Mac is using, and track which websites are reachable.

## In the menu bar

Click the two-line speed readout to see the last minute of traffic. Copy an IPv4 or IPv6 address, switch DNS for the current adapter with the double-arrow button, or open the main window.

<img src="docs/images/menu-panel-en.png" width="400" alt="Menu bar panel showing live traffic, Wi-Fi link speed, copyable IP addresses, and the DNS switch">

## In the main window

| Capability | What you can do |
| --- | --- |
| **Live traffic** | Follow ten minutes of upload and download history on the selected physical interface. Sample continuously or only while a window is visible. |
| **Network environment** | Inspect interface addresses, gateways, routing tables, DNS resolvers, and proxy settings. Expand Wi-Fi to see channel, signal strength, and link speed. |
| **Website availability** | Check multiple HTTPS endpoints on demand or on a schedule. See each target’s latest response time and one-hour success rate. Checks use HTTP HEAD and count 2xx responses as successful. |
| **DNS tools** | Apply a preset, enter custom servers, or restore automatic DNS for one adapter. Look up saved domains and inspect their addresses, routes, and IP locations. |

<img src="docs/images/overview-en.png" width="880" alt="Network Overview with a ten-minute traffic chart, current interface and gateway, and website check results">

Modules can be enabled independently. Small and medium desktop widgets display the latest snapshot from the app. Both screenshots use example network data.

## Build and install

Use Xcode 26 on macOS. Version 0.1.0 is in development. To build from the repository root, run:

```bash
./scripts/test.sh
./scripts/build.sh
./scripts/package-dmg.sh --skip-build
(cd dist && shasum -a 256 -c NetWhisker.dmg.sha256)
```

Open the DMG and drag NetWhisker into Applications. The Release app and widget support Apple silicon and Intel. Local builds use ad hoc signing by default and have not been notarized.

The interface follows your macOS language preferences and falls back to English. To select English or Simplified Chinese, open **General Settings → Language**, then quit and reopen NetWhisker.

## Data and permissions

Network counters and configuration come from macOS. DNS changes require an explicit action. Website checks are opt-in. Domain entries and results are stored locally. Site icons are fetched when a domain is added or edited, or when you explicitly refresh the icon.

Public IP location queries use DB-IP Free by default. Optional proxycheck.io and IPinfo Lite credentials can be entered in General Settings. Keys are stored as plain text in the current user's private configuration file at `~/Library/Application Support/com.speshun.netwhisker/credentials/locations.json`, with file permissions of `0600`.

## License

NetWhisker is licensed under [GPL-3.0-only](LICENSE).
