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
                TextField("筛选目的地、网关或接口", text: $filter)
                    .accessibilityLabel("筛选路由").accessibilityIdentifier("environment-route-filter")
                Picker("地址类型", selection: $family) {
                    Text("全部").tag("")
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
                    Text(routes.isEmpty ? "暂无路由" : "没有匹配的路由").foregroundStyle(.secondary)
                }
            }
            Text("\(rows.count) 条路由").font(.caption).foregroundStyle(.secondary)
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
