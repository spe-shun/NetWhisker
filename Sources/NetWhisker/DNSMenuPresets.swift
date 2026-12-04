import NetWhiskerCore

@MainActor
func dnsPresetItems(selectedAction: DNSWriteAction?, isEnabled: Bool = true,
                    select: @escaping @MainActor (DNSWriteAction) -> Void) -> [NativeMenuItem] {
    DNSWriteAction.allCases.map { action in
        let servers = action.manualServers
        let subtitle = servers.isEmpty
            ? action.presetDescription
            : action.presetDescription + " · " + servers.joined(separator: "、")
        return .action(title: action.presetTitle, subtitle: subtitle, isEnabled: isEnabled,
                       isSelected: isEnabled && selectedAction == action) {
            select(action)
        }
    }
}
