# NetWhisker

[简体中文](README.zh-CN.md)

NetWhisker is a native network monitor for macOS 26. The menu bar shows upload and download speeds. Open it to see the last minute of traffic, copy your local IP addresses, or change DNS for the current adapter. The main window and desktop widget follow your macOS language preferences, with English as the fallback. To choose English or Simplified Chinese explicitly, open **General Settings → Language**, then quit and reopen NetWhisker.

![Network overview with example data](docs/images/overview.png)

| Module | What it shows |
| --- | --- |
| Live Traffic | Upload and download rates on the selected physical interface, calculated from 64-bit byte counters and elapsed time. The main chart covers ten minutes. Sampling defaults to every two seconds while visible and every five seconds in the background. |
| Network Environment | Interfaces, addresses, gateways, routes, resolvers, proxies and network services. Wi-Fi details include link speed, channel and signal strength when available. Location access is optional and allows macOS to disclose SSID and BSSID. |
| Website Availability | Manually check one or more HTTPS URLs, or enable scheduled HEAD requests. A 2xx response counts as a success. Adjust the interval, timeout and concurrency. |
| DNS Tools | Set a preset or custom IPv4/IPv6 servers for one network service, or choose Automatic to clear its manual addresses. Look up saved domains, routes and IP locations on demand. New installations start with an empty domain list. |

Each module can be turned on or off independently. Add the small or medium NetWhisker widget from **Edit Widgets** on the desktop. It displays snapshots supplied by the app.

## Build and install

Use Xcode 26 on macOS. Version 0.1.0 is in development. To build from the repository root, run:

```bash
./scripts/test.sh
./scripts/build.sh
./scripts/package-dmg.sh --skip-build
(cd dist && shasum -a 256 -c NetWhisker.dmg.sha256)
```

Open the DMG and drag NetWhisker into Applications. The Release app and widget support Apple silicon and Intel. Local builds use ad hoc signing by default and have not been notarized.

## Data and permissions

Network counters and configuration come from macOS. DNS changes require an explicit action. Website checks are opt-in. Domain entries and results are stored locally. Site icons are fetched when a domain is added or edited, or when you explicitly refresh the icon.

Public IP location queries use DB-IP Free by default. Optional proxycheck.io and IPinfo Lite credentials can be entered in General Settings. Keys are stored as plain text in the current user's private configuration file at `~/Library/Application Support/com.speshun.netwhisker/credentials/locations.json`, with file permissions of `0600`.

## License

NetWhisker is licensed under [GPL-3.0-only](LICENSE).
