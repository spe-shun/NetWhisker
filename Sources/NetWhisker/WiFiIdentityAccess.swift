import CoreLocation
import Observation
import SwiftUI

@MainActor
protocol WiFiAuthorizationClient: AnyObject {
    var authorizationStatus: CLAuthorizationStatus { get }
    var delegate: (any CLLocationManagerDelegate)? { get set }
    func requestWhenInUseAuthorization()
}

extension CLLocationManager: WiFiAuthorizationClient {}

@MainActor @Observable
final class WiFiIdentityAccess: NSObject, CLLocationManagerDelegate {
    enum State { case unrequested, waiting, allowed, denied, restricted, unavailable }
    private(set) var state = State.unrequested
    @ObservationIgnored private let makeClient: () -> any WiFiAuthorizationClient
    @ObservationIgnored private var client: (any WiFiAuthorizationClient)?
    @ObservationIgnored private var refresh: (() -> Void)?

    init(makeClient: @escaping () -> any WiFiAuthorizationClient = { CLLocationManager() }) {
        self.makeClient = makeClient
    }

    func request(refresh: @escaping () -> Void) {
        guard state != .waiting else { return }
        self.refresh = refresh
        let manager = client ?? makeClient()
        if client == nil {
            client = manager
            manager.delegate = self
        }
        if manager.authorizationStatus == .notDetermined {
            state = .waiting
            manager.requestWhenInUseAuthorization()
        } else {
            authorizationChanged()
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor [weak self] in self?.authorizationChanged() }
    }

    func authorizationChanged() {
        guard let status = client?.authorizationStatus else { return }
        let next: State = switch status {
        case .authorizedAlways: .allowed // macOS has a single granted status.
        case .denied: .denied
        case .restricted: .restricted
        case .notDetermined: state == .waiting ? .waiting : .unrequested
        @unknown default: .unavailable
        }
        guard next != state else { return }
        state = next
        refresh?()
    }
}

struct WiFiIdentityAccessControl: View {
    let access: WiFiIdentityAccess
    let refresh: () -> Void

    var body: some View {
        Group {
            switch access.state {
            case .unrequested:
                Button(NSLocalizedString("允许定位以显示 Wi-Fi 标识…", comment: "")) { access.request(refresh: refresh) }
                    .buttonStyle(.link)
                    .help(NSLocalizedString("macOS 需要定位权限才能显示当前 Wi-Fi 的 SSID 和 BSSID。", comment: ""))
            case .waiting:
                Text(NSLocalizedString("等待定位授权…", comment: "")).foregroundStyle(.secondary)
            case .denied:
                Link(NSLocalizedString("打开定位服务设置…", comment: ""), destination: URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices")!)
                    .help(NSLocalizedString("定位访问已关闭。可在「系统设置 › 隐私与安全性 › 定位服务」中检查。", comment: ""))
            case .restricted:
                Text(NSLocalizedString("系统限制了定位访问", comment: "")).foregroundStyle(.secondary)
            case .unavailable:
                Text(NSLocalizedString("定位授权状态未知", comment: "")).foregroundStyle(.secondary)
            case .allowed:
                EmptyView()
            }
        }
        .font(.caption)
    }
}
