import NetWhiskerCore
import SwiftUI

struct EnvironmentRoutesView: View {
    let updatedAt: Date
    @State private var routes: [LocalRoute] = []
    @State private var filter = ""
    @State private var family = ""
    @State private var isLoading = true
    @State private var readError: String?

    private var filtered: [LocalRoute] {
        let query = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        return routes.filter { route in
            (family.isEmpty || route.family == family) &&
            (query.isEmpty || [route.destination, route.gateway, route.interface, route.flags].contains {
                $0.localizedCaseInsensitiveContains(query)
            })
        }
    }

    var body: some View {
        let rows = filtered
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                TextField(NSLocalizedString("筛选目的地、网关或接口", comment: ""), text: $filter)
                    .accessibilityLabel(NSLocalizedString("筛选路由", comment: "")).accessibilityIdentifier("environment-route-filter")
                Picker(NSLocalizedString("地址类型", comment: ""), selection: $family) {
                    Text(NSLocalizedString("全部", comment: "")).tag("")
                    Text("IPv4").tag("IPv4")
                    Text("IPv6").tag("IPv6")
                }
                .labelsHidden().fixedSize()
            }
            if let readError {
                Label(readError, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.secondary).textSelection(.enabled)
            }
            EnvironmentRouteTableView(routes: rows)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay {
                if isLoading && rows.isEmpty {
                    ProgressView().controlSize(.small)
                } else if rows.isEmpty && readError == nil {
                    Text(routes.isEmpty ? NSLocalizedString("暂无路由", comment: "") : NSLocalizedString("没有匹配的路由", comment: "")).foregroundStyle(.secondary)
                }
            }
            Text(String(format: NSLocalizedString("%1$@ 条路由", comment: ""), "\(rows.count)")).font(.caption).foregroundStyle(.secondary)
        }
        .padding(16)
        .task(id: updatedAt) {
            isLoading = true
            do {
                let latest = try await LocalRouteTable.read()
                try Task.checkCancellation()
                routes = latest
                readError = nil
            } catch {
                guard !Task.isCancelled else { return }
                routes = []
                readError = error.localizedDescription
            }
            isLoading = false
        }
    }
}
