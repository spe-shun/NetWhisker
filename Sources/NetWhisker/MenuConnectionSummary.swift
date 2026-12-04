import AppKit
import NetWhiskerCore
import SwiftUI

struct MenuConnectionSummary: View {
    let details: MenuConnectionDetails?
    let isLoading: Bool
    let width: CGFloat
    let openMain: () -> Void
    @State private var copiedAddress: String?

    private let expensiveHelp = "系统标记为高成本网络，例如蜂窝网络或个人热点。"

    var body: some View {
        VStack(alignment: .leading, spacing: MenuConnectionRow.spacing) {
            connectionRow
            addressRow("IPv4", addresses: details?.ipv4 ?? [], identifier: "menu-ipv4")
            addressRow("IPv6", addresses: details?.ipv6 ?? [], identifier: "menu-ipv6")
        }
        .task(id: copiedAddress) { [address = copiedAddress] in
            guard let address else { return }
            do {
                try await Task.sleep(for: .seconds(1.2))
            } catch {
                return
            }
            if copiedAddress == address { copiedAddress = nil }
        }
    }

    private var connectionRow: some View {
        HStack(spacing: 8) {
            if let details {
                HStack(spacing: 5) {
                    Image(systemName: details.kind.symbol)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text(details.kind.title).fontWeight(.medium).layoutPriority(1)
                    Text(verbatim: details.interfaceName).font(.caption.monospaced())
                        .foregroundStyle(.secondary).lineLimit(1)
                }
                .help(connectionHelp(details))
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("menu-connection-type")

                if details.isExpensive && width >= 270 {
                    Text("高成本").font(.caption2).foregroundStyle(.secondary)
                        .fixedSize()
                        .help(expensiveHelp)
                }
            } else {
                Label(isLoading ? "正在读取连接…" : "未获取到当前连接",
                      systemImage: isLoading ? "network" : "network.slash")
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("menu-connection-type")
            }
            Spacer(minLength: 0)
            if let details {
                let value = details.linkMegabitsPerSecond.map(linkRate)
                HStack(spacing: 4) {
                    if width >= 270 {
                        Text("链路").foregroundStyle(.secondary)
                    }
                    Text(value ?? "—").monospacedDigit()
                }
                .fixedSize()
                .help(value == nil ? "未获取到链路速率" : details.kind.linkRateHelp)
                .accessibilityElement(children: .ignore)
                .accessibilityAddTraits(.isStaticText)
                .accessibilityLabel("链路速率，\(value ?? "未提供")")
                .accessibilityIdentifier("menu-link-rate")
            }
            MenuOpenWindowButton(action: openMain)
        }
        .font(.callout)
        .lineLimit(1)
        .frame(height: MenuConnectionRow.height)
    }

    private func addressRow(_ title: String, addresses: [String], identifier: String) -> some View {
        let addresses = plainAddresses(addresses)
        return HStack(spacing: 8) {
            MenuAddressLabel(title: title)
                .accessibilityHidden(true)
            if let first = addresses.first {
                HStack(spacing: 5) {
                    Text(verbatim: first)
                        .font(.callout.monospaced())
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .minimumScaleFactor(width >= 300 ? 0.84 : 1)
                        .textSelection(.enabled)
                    if addresses.count > 1 {
                        Text("+\(addresses.count - 1)").font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary).fixedSize()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .help(addresses.joined(separator: "\n"))
                .contextMenu {
                    Button("拷贝 \(title) 地址") { copyAddresses([first]) }
                    if addresses.count > 1 {
                        Button("拷贝全部 \(title) 地址") { copyAddresses(addresses) }
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityAddTraits(.isStaticText)
                .accessibilityLabel("\(title)，\(addresses.joined(separator: "、"))")
                .accessibilityIdentifier(identifier + "-address")

                copyButton(title, address: first, identifier: identifier + "-copy")
            } else {
                Text("—").font(.callout).foregroundStyle(.secondary)
                    .accessibilityLabel("\(title)，未提供")
                    .accessibilityIdentifier(identifier + "-address")
            }
        }
        .frame(height: MenuConnectionRow.height)
    }

    private func plainAddresses(_ addresses: [String]) -> [String] {
        var seen: Set<String> = []
        return addresses.compactMap { address in
            let ip = String(address.prefix { $0 != "/" && $0 != "%" })
            return !ip.isEmpty && seen.insert(ip).inserted ? ip : nil
        }
    }

    private func copyButton(_ title: String, address: String, identifier: String) -> some View {
        let copied = copiedAddress == address
        let label = copied ? "已拷贝 \(title) 地址" : "拷贝 \(title) 地址"
        return Button {
            copyAddresses([address])
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .font(.system(size: 11, weight: .medium))
                .frame(width: MenuConnectionRow.height, height: MenuConnectionRow.height)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(copied ? WhiskerPalette.accent : .secondary)
        .help(label)
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }

    private func copyAddresses(_ addresses: [String]) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        if pasteboard.setString(addresses.joined(separator: "\n"), forType: .string) {
            copiedAddress = addresses.first
        }
    }

    private func connectionHelp(_ details: MenuConnectionDetails) -> String {
        let connection = details.serviceName ?? details.interfaceName
        return details.isExpensive ? connection + "\n" + expensiveHelp : connection
    }

    private func linkRate(_ megabits: Double) -> String {
        let isGigabit = megabits >= 1_000
        let value = megabits / (isGigabit ? 1_000 : 1)
        return value.formatted(.number.precision(.fractionLength(0...2))) + (isGigabit ? " Gbps" : " Mbps")
    }
}

struct MenuOpenWindowButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.up.right.square")
                .font(.system(size: 14, weight: .medium))
                .frame(width: MenuConnectionRow.height, height: MenuConnectionRow.height)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .accessibilityLabel("打开主窗口")
        .accessibilityIdentifier("menu-open-app")
        .help("打开 NetWhisker 主窗口")
    }
}

private extension MenuConnectionDetails.Kind {
    var title: String {
        switch self {
        case .wifi: "Wi-Fi"
        case .ethernet: "网线"
        case .cellular: "蜂窝网络"
        case .hotspot: "个人热点"
        case .other: "网络连接"
        }
    }

    var symbol: String {
        switch self {
        case .wifi: "wifi"
        case .ethernet: "cable.connector"
        case .cellular: "antenna.radiowaves.left.and.right"
        case .hotspot: "personalhotspot"
        case .other: "network"
        }
    }

    var linkRateHelp: String {
        self == .wifi ? "当前无线链路的发送速率" : "当前接口的链路速率"
    }
}
