import AppKit
import Foundation
import Network

/// Triggers a server restart on real network changes (NWPathMonitor) and on wake from sleep
/// (PROTOCOL.md §2.1). Calls back on `queue`.
final class NetworkWatcher {
    private var monitor: NWPathMonitor?
    private let queue: DispatchQueue
    private var signature = ""
    private var observers: [NSObjectProtocol] = []
    var onChange: ((String) -> Void)?
    var onSleep: (() -> Void)?

    init(queue: DispatchQueue) { self.queue = queue }

    func start() {
        // A cancelled NWPathMonitor cannot be restarted.
        let monitor = NWPathMonitor()
        self.monitor = monitor
        signature = "" // the first path update is the baseline
        monitor.pathUpdateHandler = { [weak self, weak monitor] path in
            guard let self, let monitor, self.monitor === monitor else { return }
            let sig = "\(path.status) | " + Beacon.interfaceSignature()
            if self.signature.isEmpty || sig == self.signature { self.signature = sig; return }
            self.signature = sig
            self.onChange?("network changed: \(Beacon.interfaceSignature())")
        }
        monitor.start(queue: queue)
        let nc = NSWorkspace.shared.notificationCenter
        observers.append(nc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: nil) { [weak self] _ in
            self?.queue.async { self?.onChange?("woke from sleep") }
        })
        observers.append(nc.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: nil) { [weak self] _ in
            self?.queue.async { self?.onSleep?() }
        })
    }

    func stop() {
        monitor?.cancel()
        monitor = nil
        observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        observers.removeAll()
    }
}
