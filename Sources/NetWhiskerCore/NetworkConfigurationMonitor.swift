import Foundation
import Network
import SystemConfiguration

private final class NetworkChangeCallback: @unchecked Sendable {
    let onChange: @Sendable () -> Void
    init(_ onChange: @escaping @Sendable () -> Void) { self.onChange = onChange }
}

protocol DashboardNetworkObserving: AnyObject, Sendable {
    var lastPathStatus: NWPath.Status? { get }
    var currentPath: NWPath? { get }
    func start()
    func stop()
}

/// Observes configuration only. It never resolves a domain or contacts an IP-location service.
public final class NetworkConfigurationMonitor: DashboardNetworkObserving, @unchecked Sendable {
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "com.speshun.netwhisker.network-changes")
    private let callback: NetworkChangeCallback
    private var pathMonitor: NWPathMonitor?
    private var store: SCDynamicStore?
    private var receivedPath: NWPath?

    var currentPath: NWPath? { lock.withLock { receivedPath } }
    var lastPathStatus: NWPath.Status? { currentPath?.status }

    public init(onChange: @escaping @Sendable () -> Void) { callback = NetworkChangeCallback(onChange) }

    public func start() {
        lock.lock(); defer { lock.unlock() }
        guard pathMonitor == nil else { return }
        let path = NWPathMonitor()
        let callback = self.callback
        path.pathUpdateHandler = { [weak self, weak path] update in
            guard let self, let path else { return }
            let isCurrent = self.lock.withLock {
                guard self.pathMonitor === path else { return false }
                self.receivedPath = update
                return true
            }
            if isCurrent { callback.onChange() }
        }
        path.start(queue: queue)
        pathMonitor = path
        var context = SCDynamicStoreContext(version: 0,
            info: Unmanaged.passUnretained(callback).toOpaque(),
            retain: { pointer in
                _ = Unmanaged<NetworkChangeCallback>.fromOpaque(pointer).retain()
                return pointer
            }, release: { pointer in
                Unmanaged<NetworkChangeCallback>.fromOpaque(pointer).release()
            }, copyDescription: nil)
        guard let store = SCDynamicStoreCreate(nil, "NetWhisker" as CFString, { _, _, info in
            guard let info else { return }
            Unmanaged<NetworkChangeCallback>.fromOpaque(info).takeUnretainedValue().onChange()
        }, &context) else { return }
        let patterns = ["State:/Network/.*", "Setup:/Network/.*"] as CFArray
        guard SCDynamicStoreSetNotificationKeys(store, nil, patterns), SCDynamicStoreSetDispatchQueue(store, queue) else { return }
        self.store = store
    }

    public func stop() {
        lock.lock(); defer { lock.unlock() }
        pathMonitor?.cancel(); pathMonitor = nil
        receivedPath = nil
        if let store { SCDynamicStoreSetDispatchQueue(store, nil) }
        store = nil
    }

    deinit { stop() }
}
