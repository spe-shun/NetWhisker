import NetWhiskerCore

@MainActor
func dnsPresetItems(for services: [NetworkServiceInfo], select: @escaping @MainActor (DNSWriteAction) -> Void) -> [NativeMenuItem] {
    let selectedAction = services.isEmpty ? nil : DNSWriteAction.allCases.first { action in
        services.allSatisfy { $0.manualServers == action.manualServers }
    }
    return dnsPresetItems(selectedAction: selectedAction, isEnabled: !services.isEmpty, select: select)
}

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
